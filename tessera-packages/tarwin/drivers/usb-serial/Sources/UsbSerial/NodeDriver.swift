// The CDC ACM class driver as a DeviceKit driver (DeviceKit.md sections
// 6.4 and 15): the driver of the node of a function's communication
// interface. It opens a `UsbDevice` session on that node, brings the
// function up with `UsbSerialDriver`, and registers `Serial` on the node
// once the function carries bytes.

import SerialPort
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

/// The memory of the `UsbDevice` session: a fresh A.4 ring pair of 64-byte
/// records and the transfer region, both shared with the USB host driver.
public struct UsbSerialSessionMemory: Sendable {
  public let ring: UsbRingMapping
  public let region: UsbTransferRegion
  public init(ring: UsbRingMapping, region: UsbTransferRegion) {
    self.ring = ring
    self.region = region
  }
}

/// The port's stream as the driver's process has it mapped: a fresh ring
/// pair of 64-byte records, shared with the port's client.
public struct UsbSerialStream: @unchecked Sendable {
  public let words: UnsafeBufferPointer<Atomic<UInt32>>
  public init(words: UnsafeBufferPointer<Atomic<UInt32>>) { self.words = words }
}

/// What the driver's process gives the driver. The driver runtime
/// implements it. Every mapping stays alive until `released()`.
public protocol UsbSerialEnvironment: Sendable {
  /// Memory for the session, the region at least `regionBytes` long.
  func sessionMemory(regionBytes: Int) -> Result<UsbSerialSessionMemory, DriverError>
  /// The port's stream, its rings of `backlog` records.
  func stream(backlog: Int) -> Result<UsbSerialStream, DriverError>
  /// Waits on the driver's port for the USB host's signal that the session
  /// has completions, or until `milliseconds` pass. Used only while the
  /// function is brought up.
  func awaitSession(milliseconds: UInt32) -> Bool
  /// The port's client sleeps on the stream: wake it.
  func signalClient()
  /// The port went away: its client asks the endpoint anew.
  func portChanged()
  /// The session is closed and neither ring is touched again.
  func released()
}

/// The driver's state, under one lock: `UsbSerialDriver` is one loop's.
final class UsbSerialCore: Sendable {
  enum Phase { case starting, running, suspended, leaving, stopped, failed, removed }

  struct State {
    var driver: UsbSerialDriver
    var phase = Phase.starting
    var failure: DriverError?
  }

  let usb: any UsbDeviceEndpoint
  let session: UInt16
  let environment: any UsbSerialEnvironment
  let log: any DriverLog
  let state: Mutex<State>

  init(
    usb: any UsbDeviceEndpoint, session: UInt16, environment: any UsbSerialEnvironment,
    log: any DriverLog, driver: consuming sending UsbSerialDriver
  ) {
    self.usb = usb
    self.session = session
    self.environment = environment
    self.log = log
    state = Mutex(State(driver: driver))
  }

  /// One step of the function, then what it owes its two peers. Returns
  /// the phase afterwards.
  @discardableResult
  func turn(_ step: (UsbSerialDriver) -> UsbSerialService) -> Phase {
    struct Owed {
      var host = false
      var client = false
      var changed = false
      var phase = Phase.stopped
      var messages: [(DeviceKitLogLevel, String)] = []
    }
    let owed: Owed = state.withLock { state in
      var owed = Owed()
      owed.phase = state.phase
      switch state.phase {
      case .starting, .running, .suspended, .leaving: break
      case .stopped, .failed, .removed: return owed
      }
      let result = step(state.driver)
      owed.host = result.notifyHost
      owed.client = result.notifyClient
      for event in result.events {
        switch event {
        case .ready:
          if state.phase == .starting { state.phase = .running }
          owed.messages.append((.info, "function ready"))
        case .failed(let error):
          state.phase = .failed
          state.failure = error
          owed.changed = true
          owed.messages.append((.error, "function given up: \(error)"))
        case .removed:
          state.phase = .removed
          owed.changed = true
        case .wokeUp:
          owed.messages.append((.info, "device woke itself"))
        }
      }
      owed.phase = state.phase
      return owed
    }
    for (level, message) in owed.messages {
      log.write(level: level, category: "function", message: message)
    }
    if owed.host, case .failure(let error) = usb.requestsWaiting(session: session),
      error != .deviceRemoved
    {
      log.write(level: .error, category: "usb", message: "host not signalled: \(error)")
    }
    if owed.client { environment.signalClient() }
    if owed.changed { environment.portChanged() }
    return owed.phase
  }

  func phase() -> Phase { state.withLock { $0.phase } }

  /// Moves between running and a quiet phase. Nil when the driver is in
  /// neither `from` phase.
  func move(from: Phase, to: Phase, _ step: (UsbSerialDriver) -> UsbSerialService) -> Phase? {
    let moved = state.withLock { state in
      guard state.phase == from else { return false }
      state.phase = to
      return true
    }
    guard moved else { return nil }
    return turn(step)
  }

  /// Ends the driver's use of the session. True when this call ended it.
  func close(to phase: Phase) -> Bool {
    let was = state.withLock { state in
      let was = state.phase
      switch was {
      case .stopped: break
      case .removed, .failed: if phase == .stopped { state.phase = .stopped }
      default: state.phase = phase
      }
      return was
    }
    guard was != .stopped else { return false }
    // Closing cancels what the session has on the bus; a device that is
    // gone has nothing there.
    usb.close(session: session)
    environment.released()
    return true
  }

  func summary() -> String {
    state.withLock { state in
      let phase: String
      switch state.phase {
      case .starting: phase = "starting"
      case .running: phase = "running"
      case .suspended: phase = "suspended"
      case .leaving: phase = "leaving"
      case .stopped: phase = "stopped"
      case .failed: phase = "failed (\(state.failure.map { "\($0)" } ?? "unknown"))"
      case .removed: phase = "removed"
      }
      let counts = state.driver.counters
      let line = state.driver.lineCoding.map { "\($0.bitsPerSecond) bit/s" } ?? "line unknown"
      return "\(phase), \(line), sent \(counts.bytesSent) bytes"
        + ", received \(counts.bytesReceived) bytes, lost \(counts.bytesLost) bytes"
        + ", receive errors \(counts.receiveErrors), records refused \(counts.recordsRefused)"
    }
  }
}

/// The `Serial` endpoint of the function.
public final class UsbSerialPortEndpoint: SerialPortEndpoint {
  private let core: UsbSerialCore
  public let description: SerialPortDescription

  init(core: UsbSerialCore, description: SerialPortDescription) {
    self.core = core
    self.description = description
  }

  private func gone(_ phase: UsbSerialCore.Phase) -> DriverError? {
    switch phase {
    case .starting, .running, .suspended: return nil
    case .failed: return .deviceNotResponding
    case .leaving, .stopped, .removed: return .deviceRemoved
    }
  }

  public func state() -> Result<SerialPortState, DriverError> {
    core.state.withLock { state in
      if let error = gone(state.phase) { return .failure(error) }
      return .success(
        SerialPortState(
          lineCoding: state.driver.lineCoding, controlLines: state.driver.controlLines,
          signals: state.driver.signals, counters: state.driver.counters))
    }
  }

  public func streamWaiting() -> Result<Void, DriverError> {
    let phase = core.turn { $0.service() }
    if let error = gone(phase) { return .failure(error) }
    return .success(())
  }
}

/// The driver of one CDC ACM function's node. The process's port loop
/// calls `sessionSignalled()` when the USB host signals the session.
public final class UsbSerialNodeDriver: Driver {
  private let environment: any UsbSerialEnvironment
  private let configuration: UsbSerialConfiguration
  private let running = Mutex<UsbSerialCore?>(nil)

  /// How long a function may take to come up, in the slices the
  /// environment is asked to wait for.
  private static let bringUpSliceMilliseconds: UInt32 = 100
  private static let bringUpSlices = 50
  /// More completions than any bring-up produces: a device that keeps
  /// answering without ever becoming ready is given up.
  private static let bringUpTurns = 4096

  public init(
    environment: any UsbSerialEnvironment,
    configuration: UsbSerialConfiguration = UsbSerialConfiguration()
  ) {
    self.environment = environment
    self.configuration = configuration
  }

  public static var manifestEntry: DriverManifestEntry { UsbSerialDriver.manifestEntry }

  /// What a node is to this driver.
  private enum Subject {
    /// An ACM function's communication interface.
    case acm(interface: UInt8)
    /// A bridge chip: its interface's node, or the device's when the
    /// chip's requests go to the device, where its port is the first
    /// interface.
    case bridge(UsbSerialBridge, interface: UInt8)
  }

  private static func subject(of node: NodeInfo) -> Subject? {
    let number = node.properties["usb.interfaceNumber"]?.numeric
    if let number, number > 0xff { return nil }
    if let vendor = node.properties["usb.vendor"]?.numeric, vendor <= 0xffff,
      let product = node.properties["usb.product"]?.numeric, product <= 0xffff,
      let bridge = UsbSerialBridge.known(vendor: UInt16(vendor), product: UInt16(product))
    {
      if bridge.ownsDevice { return number == nil ? .bridge(bridge, interface: 0) : nil }
      guard let number, node.properties["usb.interfaceClass"]?.numeric == 0xff else { return nil }
      return .bridge(bridge, interface: UInt8(number))
    }
    guard node.properties["usb.interfaceClass"]?.numeric == 2,
      node.properties["usb.interfaceSubclass"]?.numeric == 2, let number
    else { return nil }
    return .acm(interface: UInt8(number))
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.subject(of: node) == nil
      ? .decline("node is neither a CDC ACM communication interface nor a known serial bridge")
      : .accept(0)
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let subject = Self.subject(of: node) else {
      return .failure(
        .unsupported("node is neither a CDC ACM communication interface nor a known serial bridge"))
    }
    guard let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("device node has no handle"))
    }
    let usb: any UsbDeviceEndpoint
    switch await context.connect(node: own, as: UsbDeviceFamily.self) {
    case .failure(let error): return .failure(error)
    case .success(let endpoint): usb = endpoint
    }
    let function: UsbSerialFunction
    switch subject {
    case .acm(let number):
      // The function this interface leads, and only if the node reaches
      // all of it: the data interface is the function's as much as this
      // one.
      guard
        let found = UsbSerialFunction(
          configuration: usb.device.configuration, bytes: usb.device.configurationBytes,
          controlInterface: number)
      else {
        return .failure(.unsupported("the interface describes no ACM function"))
      }
      function = found
    case .bridge(let bridge, let number):
      guard
        let found = UsbSerialFunction(
          bridge: bridge, device: usb.device.descriptor,
          configuration: usb.device.configuration, interface: number)
      else {
        return .failure(.unsupported("the chip is not one this driver speaks to"))
      }
      // A chip whose requests go to the device needs the device's session.
      if bridge.ownsDevice, case .interfaces = usb.scope {
        return .failure(.unsupported("the node does not reach the chip's device requests"))
      }
      function = found
    }
    if case .interfaces(let reach) = usb.scope, !function.interfaces.isSubset(of: reach) {
      return .failure(.unsupported("the node does not reach the function's data interface"))
    }

    let memory: UsbSerialSessionMemory
    switch environment.sessionMemory(regionBytes: configuration.regionBytes) {
    case .failure(let error): return .failure(error)
    case .success(let granted): memory = granted
    }
    guard memory.region.count >= configuration.regionBytes,
      let client = UsbDeviceRingClient(ring: memory.ring.words)
    else {
      environment.released()
      return .failure(.invalidRequest("the session memory is not a ring pair and a region"))
    }
    let stream: UsbSerialStream
    switch environment.stream(backlog: configuration.streamBacklog) {
    case .failure(let error):
      environment.released()
      return .failure(error)
    case .success(let granted): stream = granted
    }
    let session: UInt16
    switch usb.open(ring: memory.ring, region: memory.region) {
    case .failure(let error):
      environment.released()
      return .failure(error)
    case .success(let opened): session = opened
    }
    guard
      let driver = UsbSerialDriver(
        function: function, configuration: configuration, client: client, region: memory.region,
        stream: stream.words)
    else {
      usb.close(session: session)
      environment.released()
      return .failure(.invalidRequest("the stream is not a fresh ring pair"))
    }
    let log = context.log()
    let core = UsbSerialCore(
      usb: usb, session: session, environment: environment, log: log, driver: driver)

    // Bring-up: every step continues from a completion of the one before.
    var phase = core.turn { $0.start() }
    var slices = 0
    var turns = 0
    while phase == .starting, slices < Self.bringUpSlices, turns < Self.bringUpTurns {
      if environment.awaitSession(milliseconds: Self.bringUpSliceMilliseconds) {
        turns += 1
      } else {
        slices += 1
      }
      phase = core.turn { $0.service() }
    }
    let registration = core.state.withLock { $0.driver.registration }
    guard phase == .running, let registration else {
      let error: DriverError
      switch phase {
      case .removed: error = .deviceRemoved
      case .failed: error = core.state.withLock { $0.failure } ?? .deviceNotResponding
      default: error = .deviceNotResponding
      }
      _ = core.close(to: .stopped)
      return .failure(error)
    }
    let endpoint = UsbSerialPortEndpoint(
      core: core,
      description: SerialPortDescription(
        sendsBreak: registration.sendsBreak, reportsSignals: registration.reportsSignals))
    if usb.device.configuration.remoteWakeup {
      context.setProperty(key: "power.wakeCapable", value: .bool(true))
    }
    if case .failure(let error) = context.register(
      node: own, implementation: endpoint, as: SerialFamily.self)
    {
      _ = core.close(to: .stopped)
      return .failure(error)
    }
    running.withLock { $0 = core }
    log.write(
      level: .info, category: "lifecycle",
      message: "started: " + core.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// The USB host put completions on the session's ring.
  public func sessionSignalled() {
    guard let core = running.withLock({ $0 }) else { return }
    core.turn { $0.service() }
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    let taken = running.withLock { running in
      let core = running
      running = nil
      return core
    }
    guard let core = taken else { return .success(()) }
    if core.close(to: reason == .removed ? .removed : .stopped) {
      environment.portChanged()
    }
    return .success(())
  }

  /// Every suspended state is the same to the function: its transfers come
  /// off the bus, so the USB core can suspend the device, and bytes the
  /// client sends meanwhile wait.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    switch core.phase() {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    default: break
    }
    guard core.move(from: .running, to: .suspended, { $0.suspend() }) != nil else {
      return .failure(.invalidRequest("driver is not running"))
    }
    return .success(())
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    switch core.phase() {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    default: break
    }
    guard let phase = core.move(from: .suspended, to: .running, { $0.resume() }) else {
      return .failure(.invalidRequest("driver is not suspended"))
    }
    switch phase {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    default: return .success(())
    }
  }

  /// Takes the function's transfers off the bus; the port answers
  /// `deviceRemoved` from here on.
  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else { return .success(()) }
    switch core.phase() {
    case .running:
      _ = core.move(from: .running, to: .leaving, { $0.suspend() })
    case .suspended:
      _ = core.move(from: .suspended, to: .leaving, { _ in UsbSerialService() })
    default: break
    }
    environment.portChanged()
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard let core = running.withLock({ $0 }) else { return "not started" }
    return core.summary()
  }
}
