// The CDC network class driver as a DeviceKit driver (DeviceKit.md sections
// 6.4, 8.2 and 11.2): the driver of the node of a function's communication
// interface. It opens a `UsbDevice` session on that node, brings the
// function up with `UsbNetworkDriver`, and registers `NetworkInterface` on
// the node once the function carries frames.

import NetworkInterface
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

/// The memory of the `UsbDevice` session: a fresh A.4 ring pair of 64-byte
/// records and the transfer region, both shared with the USB host driver.
public struct UsbNetworkSessionMemory: Sendable {
  public let ring: UsbRingMapping
  public let region: UsbTransferRegion
  public init(ring: UsbRingMapping, region: UsbTransferRegion) {
    self.ring = ring
    self.region = region
  }
}

/// The interface as the network stack granted it: the fresh ring pair of
/// its one queue, the frame memory its records point into as this process
/// has it pinned, and the grant's epoch, which every record carries.
public struct UsbNetworkInterfaceGrant: @unchecked Sendable {
  public let frames: UnsafeBufferPointer<Atomic<UInt32>>
  public let memory: any UsbNetworkFrameMemory & Sendable
  public let epoch: UInt64
  public init(
    frames: UnsafeBufferPointer<Atomic<UInt32>>, memory: any UsbNetworkFrameMemory & Sendable,
    epoch: UInt64
  ) {
    self.frames = frames
    self.memory = memory
    self.epoch = epoch
  }
}

/// What the driver's process gives the driver. The driver runtime
/// implements it. Every mapping stays alive until `released()`.
public protocol UsbNetworkEnvironment: Sendable {
  /// Memory for the session, the region at least `regionBytes` long.
  func sessionMemory(regionBytes: Int) -> Result<UsbNetworkSessionMemory, DriverError>
  /// The interface's network ring pair of `frameBacklog` records and its
  /// frame memory (Tarwin.md section 21.4).
  func interface(frameBacklog: Int) -> Result<UsbNetworkInterfaceGrant, DriverError>
  /// Waits on the driver's port for the USB host's signal that the session
  /// has completions, or until `milliseconds` pass. Used only while the
  /// function is brought up.
  func awaitSession(milliseconds: UInt32) -> Bool
  /// The network stack sleeps on the frame ring: wake it.
  func signalStack()
  /// The link came up, went down or changed speed, or the interface went
  /// away: the stack asks the endpoint anew.
  func interfaceChanged()
  /// The session is closed and neither ring is touched again.
  func released()
}

/// The driver's state, under one lock: `UsbNetworkDriver` is one loop's.
final class UsbNetworkCore: Sendable {
  enum Phase { case starting, running, suspended, leaving, stopped, failed, removed }

  struct State {
    var driver: UsbNetworkDriver
    var phase = Phase.starting
    var link = NetworkLink(connected: false)
    var failure: DriverError?
  }

  let usb: any UsbDeviceEndpoint
  let session: UInt16
  let environment: any UsbNetworkEnvironment
  let log: any DriverLog
  let state: Mutex<State>

  init(
    usb: any UsbDeviceEndpoint, session: UInt16, environment: any UsbNetworkEnvironment,
    log: any DriverLog, driver: consuming sending UsbNetworkDriver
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
  func turn(_ step: (UsbNetworkDriver) -> UsbNetworkService) -> Phase {
    struct Owed {
      var host = false
      var stack = false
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
      owed.stack = result.notifyStack
      for event in result.events {
        switch event {
        case .ready(let registration):
          if state.phase == .starting { state.phase = .running }
          state.link.connected = state.driver.linkConnected
          owed.messages.append(
            (.info, "function ready, largest frame \(registration.maximumFrameBytes) bytes"))
        case .link(let connected):
          state.link.connected = connected
          if !connected {
            state.link.receiveBitsPerSecond = 0
            state.link.transmitBitsPerSecond = 0
          }
          owed.changed = true
        case .speed(let receive, let transmit):
          let before = state.link
          state.link.receiveBitsPerSecond = UInt64(receive)
          state.link.transmitBitsPerSecond = UInt64(transmit)
          owed.changed = owed.changed || state.link != before
        case .failed(let error):
          state.phase = .failed
          state.failure = error
          state.link = NetworkLink(connected: false)
          owed.changed = true
          owed.messages.append((.error, "function given up: \(error)"))
        case .removed:
          state.phase = .removed
          state.link = NetworkLink(connected: false)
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
    if owed.stack { environment.signalStack() }
    if owed.changed { environment.interfaceChanged() }
    return owed.phase
  }

  func phase() -> Phase { state.withLock { $0.phase } }

  /// Moves between running and a quiet phase. Nil when the driver is in
  /// neither `from` phase.
  func move(from: Phase, to: Phase, _ step: (UsbNetworkDriver) -> UsbNetworkService) -> Phase? {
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
      state.link = NetworkLink(connected: false)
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
      let counts = state.driver.statistics
      return
        "\(phase), \(state.driver.function.model), link \(state.link.connected ? "up" : "down")"
        + ", sent \(counts.framesSent) frames \(counts.bytesSent) bytes"
        + ", received \(counts.framesReceived) frames \(counts.bytesReceived) bytes"
        + ", transmit errors \(counts.transmitErrors), receive errors \(counts.receiveErrors)"
        + ", records refused \(counts.recordsRefused)"
    }
  }
}

/// The `NetworkInterface` endpoint of the function.
public final class UsbNetworkInterfaceEndpoint: NetworkInterfaceEndpoint {
  private let core: UsbNetworkCore
  public let description: NetworkInterfaceDescription

  init(core: UsbNetworkCore, description: NetworkInterfaceDescription) {
    self.core = core
    self.description = description
  }

  private func gone(_ phase: UsbNetworkCore.Phase) -> DriverError? {
    switch phase {
    case .starting, .running, .suspended: return nil
    case .failed: return .deviceNotResponding
    case .leaving, .stopped, .removed: return .deviceRemoved
    }
  }

  public func link() -> Result<NetworkLink, DriverError> {
    core.state.withLock { state in
      if let error = gone(state.phase) { return .failure(error) }
      return .success(state.link)
    }
  }

  public func counters() -> Result<NetworkInterfaceCounters, DriverError> {
    core.state.withLock { state in
      if let error = gone(state.phase) { return .failure(error) }
      let counts = state.driver.statistics
      var counters = NetworkInterfaceCounters()
      counters.framesSent = counts.framesSent
      counters.bytesSent = counts.bytesSent
      counters.framesReceived = counts.framesReceived
      counters.bytesReceived = counts.bytesReceived
      counters.transmitErrors = counts.transmitErrors
      counters.receiveErrors = counts.receiveErrors
      return .success(counters)
    }
  }

  public func setReceiveFilter(_ filter: NetworkReceiveFilter) -> Result<Void, DriverError> {
    if case .failure(let error) = filter.validate() { return .failure(error) }
    let phase = core.turn { $0.setFilter(filter) }
    if let error = gone(phase) { return .failure(error) }
    return .success(())
  }

  public func framesWaiting(queue: Int) -> Result<Void, DriverError> {
    guard NetworkInterfaceFamily.validQueue(queue, in: description) else {
      return .failure(.invalidRequest("the interface has one queue"))
    }
    let phase = core.turn { $0.service() }
    if let error = gone(phase) { return .failure(error) }
    return .success(())
  }
}

/// The driver of one CDC network function's node. The process's port loop
/// calls `sessionSignalled()` when the USB host signals the session.
public final class UsbNetworkNodeDriver: Driver {
  private let environment: any UsbNetworkEnvironment
  private let configuration: UsbNetworkConfiguration
  private let running = Mutex<UsbNetworkCore?>(nil)

  /// How long a function may take to come up, in the slices the
  /// environment is asked to wait for.
  private static let bringUpSliceMilliseconds: UInt32 = 100
  private static let bringUpSlices = 50
  /// More completions than any bring-up produces: a device that keeps
  /// answering without ever becoming ready is given up.
  private static let bringUpTurns = 4096
  /// The smallest payload an interface is asked to carry (IPv4's minimum).
  private static let minimumTransmissionUnit = 68

  public init(
    environment: any UsbNetworkEnvironment,
    configuration: UsbNetworkConfiguration = UsbNetworkConfiguration()
  ) {
    self.environment = environment
    self.configuration = configuration
  }

  public static var manifestEntry: DriverManifestEntry { UsbNetworkDriver.manifestEntry }

  /// The interface number of a node that is a communication interface of
  /// one of the two models.
  private static func interface(of node: NodeInfo) -> UInt8? {
    guard node.properties["usb.interfaceClass"]?.numeric == 2,
      let subclass = node.properties["usb.interfaceSubclass"]?.numeric,
      subclass == 0x06 || subclass == 0x0d,
      let number = node.properties["usb.interfaceNumber"]?.numeric, number <= 0xff
    else { return nil }
    return UInt8(number)
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.interface(of: node) == nil
      ? .decline("node is not a CDC ECM or NCM communication interface") : .accept(0)
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let number = Self.interface(of: node) else {
      return .failure(.unsupported("node is not a CDC ECM or NCM communication interface"))
    }
    guard let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("device node has no handle"))
    }
    let usb: any UsbDeviceEndpoint
    switch await context.connect(node: own, as: UsbDeviceFamily.self) {
    case .failure(let error): return .failure(error)
    case .success(let endpoint): usb = endpoint
    }
    // The function this interface leads, and only if the node reaches all
    // of it: the data interface is the function's as much as this one.
    let functions = UsbNetworkFunction.functions(
      configuration: usb.device.configuration, bytes: usb.device.configurationBytes)
    guard let function = functions.first(where: { $0.controlInterface == number }) else {
      return .failure(.unsupported("the interface describes no ECM or NCM function"))
    }
    if case .interfaces(let reach) = usb.scope, !function.interfaces.isSubset(of: reach) {
      return .failure(.unsupported("the node does not reach the function's data interface"))
    }

    let memory: UsbNetworkSessionMemory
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
    let grant: UsbNetworkInterfaceGrant
    switch environment.interface(frameBacklog: configuration.frameBacklog) {
    case .failure(let error):
      environment.released()
      return .failure(error)
    case .success(let granted): grant = granted
    }
    let session: UInt16
    switch usb.open(ring: memory.ring, region: memory.region) {
    case .failure(let error):
      environment.released()
      return .failure(error)
    case .success(let opened): session = opened
    }
    guard
      let driver = UsbNetworkDriver(
        function: function, configuration: configuration, client: client, region: memory.region,
        frames: grant.frames, memory: grant.memory, epoch: grant.epoch)
    else {
      usb.close(session: session)
      environment.released()
      return .failure(.invalidRequest("the interface grant is not a ring pair with an epoch"))
    }
    let log = context.log()
    let core = UsbNetworkCore(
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
    let hardwareAddress = registration.hardwareAddress
    guard
      let description = NetworkInterfaceDescription(
        hardwareAddress: hardwareAddress,
        minimumTransmissionUnit: min(
          Self.minimumTransmissionUnit, registration.maximumTransmissionUnit),
        maximumTransmissionUnit: registration.maximumTransmissionUnit, queues: registration.queues,
        offloads: NetworkInterfaceOffloads(rawValue: registration.offloads),
        reportsLink: registration.reportsLink,
        wakeOnPattern: usb.device.configuration.remoteWakeup)
    else {
      _ = core.close(to: .stopped)
      return .failure(.invalidRequest("the device described an invalid network interface"))
    }
    context.setProperty(key: "net.macAddress", value: .bytes(hardwareAddress.bytes))
    let endpoint = UsbNetworkInterfaceEndpoint(core: core, description: description)
    if case .failure(let error) = context.register(
      node: own, implementation: endpoint, as: NetworkInterfaceFamily.self)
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
      environment.interfaceChanged()
    }
    return .success(())
  }

  /// Every suspended state is the same to the function: its transfers come
  /// off the bus, so the USB core can suspend the device, and frames the
  /// stack sends meanwhile wait.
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

  /// Takes the function's transfers off the bus; the interface answers
  /// `deviceRemoved` from here on.
  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else { return .success(()) }
    switch core.phase() {
    case .running:
      _ = core.move(from: .running, to: .leaving, { $0.suspend() })
    case .suspended:
      _ = core.move(from: .suspended, to: .leaving, { _ in UsbNetworkService() })
    default: break
    }
    environment.interfaceChanged()
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard let core = running.withLock({ $0 }) else { return "not started" }
    return core.summary()
  }
}
