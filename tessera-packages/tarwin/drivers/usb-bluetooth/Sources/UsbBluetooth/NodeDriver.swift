// The Bluetooth USB transport as a DeviceKit driver (DeviceKit.md sections
// 6.4 and 15): the driver of a controller's node, which is the device's
// node when the device is nothing but a controller and the node of the
// controller's first interface inside a composite device. It opens a
// `UsbDevice` session on that node, puts the controller's pipes to work
// with `UsbBluetoothDriver`, and registers `Bluetooth` on the node.

import BluetoothTransport
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

/// The memory of the `UsbDevice` session: a fresh A.4 ring pair of 64-byte
/// records and the transfer region, both shared with the USB host driver.
public struct UsbBluetoothSessionMemory: Sendable {
  public let ring: UsbRingMapping
  public let region: UsbTransferRegion
  public init(ring: UsbRingMapping, region: UsbTransferRegion) {
    self.ring = ring
    self.region = region
  }
}

/// The transport's stream as the driver's process has it mapped: a fresh
/// ring pair of 64-byte records, shared with the Bluetooth service.
public struct UsbBluetoothStream: @unchecked Sendable {
  public let words: UnsafeBufferPointer<Atomic<UInt32>>
  public init(words: UnsafeBufferPointer<Atomic<UInt32>>) { self.words = words }
}

/// What the driver's process gives the driver. The driver runtime
/// implements it. Every mapping stays alive until `released()`.
public protocol UsbBluetoothEnvironment: Sendable {
  /// Memory for the session, the region at least `regionBytes` long.
  func sessionMemory(regionBytes: Int) -> Result<UsbBluetoothSessionMemory, DriverError>
  /// The transport's stream, its rings of `backlog` records.
  func stream(backlog: Int) -> Result<UsbBluetoothStream, DriverError>
  /// Waits on the driver's port for the USB host's signal that the session
  /// has completions, or until `milliseconds` pass. Used only while the
  /// controller is brought up.
  func awaitSession(milliseconds: UInt32) -> Bool
  /// The Bluetooth service sleeps on the stream: wake it.
  func signalClient()
  /// The transport went away: the service asks the endpoint anew.
  func transportChanged()
  /// The session is closed and neither ring is touched again.
  func released()
}

/// The driver's state, under one lock: `UsbBluetoothDriver` is one loop's.
final class UsbBluetoothCore: Sendable {
  enum Phase { case starting, running, suspended, leaving, stopped, failed, removed }

  struct State {
    var driver: UsbBluetoothDriver
    var phase = Phase.starting
    var failure: DriverError?
  }

  let usb: any UsbDeviceEndpoint
  let session: UInt16
  let environment: any UsbBluetoothEnvironment
  let log: any DriverLog
  let state: Mutex<State>

  init(
    usb: any UsbDeviceEndpoint, session: UInt16, environment: any UsbBluetoothEnvironment,
    log: any DriverLog, driver: consuming sending UsbBluetoothDriver
  ) {
    self.usb = usb
    self.session = session
    self.environment = environment
    self.log = log
    state = Mutex(State(driver: driver))
  }

  /// One step of the controller, then what it owes its two peers. Returns
  /// the phase afterwards.
  @discardableResult
  func turn(_ step: (UsbBluetoothDriver) -> UsbBluetoothService) -> Phase {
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
          owed.messages.append((.info, "controller ready"))
        case .failed(let error):
          state.phase = .failed
          state.failure = error
          owed.changed = true
          owed.messages.append((.error, "controller given up: \(error)"))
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
      log.write(level: level, category: "controller", message: message)
    }
    if owed.host, case .failure(let error) = usb.requestsWaiting(session: session),
      error != .deviceRemoved
    {
      log.write(level: .error, category: "usb", message: "host not signalled: \(error)")
    }
    if owed.client { environment.signalClient() }
    if owed.changed { environment.transportChanged() }
    return owed.phase
  }

  func phase() -> Phase { state.withLock { $0.phase } }

  /// Moves between running and a quiet phase. Nil when the driver is in
  /// neither `from` phase.
  func move(from: Phase, to: Phase, _ step: (UsbBluetoothDriver) -> UsbBluetoothService) -> Phase? {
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
      return "\(phase), sent \(counts.commandsSent) commands and \(counts.dataPacketsSent) data packets"
        + ", received \(counts.eventsReceived) events and \(counts.dataPacketsReceived) data packets"
        + ", lost \(counts.packetsLost) packets, receive errors \(counts.receiveErrors)"
        + ", bytes discarded \(counts.bytesDiscarded), records refused \(counts.recordsRefused)"
    }
  }
}

/// The `Bluetooth` endpoint of the controller.
public final class UsbBluetoothTransportEndpoint: BluetoothTransportEndpoint {
  private let core: UsbBluetoothCore
  public let description: BluetoothTransportDescription

  init(core: UsbBluetoothCore, description: BluetoothTransportDescription) {
    self.core = core
    self.description = description
  }

  private func gone(_ phase: UsbBluetoothCore.Phase) -> DriverError? {
    switch phase {
    case .starting, .running, .suspended: return nil
    case .failed: return .deviceNotResponding
    case .leaving, .stopped, .removed: return .deviceRemoved
    }
  }

  public func counters() -> Result<BluetoothTransportCounters, DriverError> {
    core.state.withLock { state in
      if let error = gone(state.phase) { return .failure(error) }
      return .success(state.driver.counters)
    }
  }

  public func streamWaiting() -> Result<Void, DriverError> {
    let phase = core.turn { $0.service() }
    if let error = gone(phase) { return .failure(error) }
    return .success(())
  }

  public func selectVoice(setting: Int) -> Result<Void, DriverError> {
    var refusal: DriverError?
    let phase = core.turn { driver in
      if let error = driver.selectVoice(setting: setting) { refusal = error }
      return driver.service()
    }
    if let refusal { return .failure(refusal) }
    if let error = gone(phase) { return .failure(error) }
    return .success(())
  }
}

/// The driver of one Bluetooth controller's node. The process's port loop
/// calls `sessionSignalled()` when the USB host signals the session.
public final class UsbBluetoothNodeDriver: Driver {
  private let environment: any UsbBluetoothEnvironment
  private let configuration: UsbBluetoothConfiguration
  private let running = Mutex<UsbBluetoothCore?>(nil)

  /// How long a controller may take to come up, in the slices the
  /// environment is asked to wait for.
  private static let bringUpSliceMilliseconds: UInt32 = 100
  private static let bringUpSlices = 50
  /// More completions than any bring-up produces: a device that keeps
  /// answering without ever becoming ready is given up.
  private static let bringUpTurns = 4096

  public init(
    environment: any UsbBluetoothEnvironment,
    configuration: UsbBluetoothConfiguration = UsbBluetoothConfiguration()
  ) {
    self.environment = environment
    self.configuration = configuration
  }

  public static var manifestEntry: DriverManifestEntry { UsbBluetoothDriver.manifestEntry }

  /// What a node is to this driver.
  enum Binding: Equatable {
    /// The node of a device that is nothing but a controller.
    case device
    /// The node of a controller's interface inside a composite device.
    case interface(UInt8)
  }

  private static func matches(
    _ node: NodeInfo, _ prefix: String
  ) -> Bool {
    node.properties["usb.\(prefix)Class"]?.numeric == UInt64(UsbBluetoothFunction.classCode.class)
      && node.properties["usb.\(prefix)Subclass"]?.numeric
        == UInt64(UsbBluetoothFunction.classCode.subclass)
      && node.properties["usb.\(prefix)Protocol"]?.numeric
        == UInt64(UsbBluetoothFunction.classCode.protocol)
  }

  /// Nil for a node that is neither. The interfaces of a device that
  /// declares the class as a whole are left to the driver of the device's
  /// node: commands go to the device there, which an interface's session
  /// does not reach.
  static func binding(of node: NodeInfo) -> Binding? {
    if let number = node.properties["usb.interfaceNumber"]?.numeric {
      guard number <= 0xff, matches(node, "interface"),
        node.properties["usb.deviceClass"]?.numeric
          != UInt64(UsbBluetoothFunction.classCode.class)
      else { return nil }
      return .interface(UInt8(number))
    }
    return matches(node, "device") ? .device : nil
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.binding(of: node) == nil
      ? .decline("node is not a Bluetooth controller") : .accept(0)
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let binding = Self.binding(of: node) else {
      return .failure(.unsupported("node is not a Bluetooth controller"))
    }
    guard let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("device node has no handle"))
    }
    let usb: any UsbDeviceEndpoint
    switch await context.connect(node: own, as: UsbDeviceFamily.self) {
    case .failure(let error): return .failure(error)
    case .success(let endpoint): usb = endpoint
    }
    let found: UsbBluetoothFunction?
    switch binding {
    case .device:
      found = UsbBluetoothFunction.first(
        device: usb.device.descriptor, configuration: usb.device.configuration)
    case .interface(let number):
      found = UsbBluetoothFunction(
        device: usb.device.descriptor, configuration: usb.device.configuration, interface: number)
    }
    guard var function = found else {
      return .failure(.unsupported("the node describes no Bluetooth controller"))
    }
    // The session has to reach where commands go and the three endpoints.
    // The voice interface the node does not reach is not the driver's:
    // the controller is driven without voice, as one that has none.
    switch usb.scope {
    case .device: break
    case .interfaces(let reach):
      guard function.commandRecipient == .interface, reach.contains(function.interface)
      else { return .failure(.unsupported("the node does not reach the controller")) }
      if let voice = function.voice, !reach.contains(voice.number) {
        function = function.droppingVoice()
      }
    }

    let memory: UsbBluetoothSessionMemory
    switch environment.sessionMemory(regionBytes: configuration.regionBytes(function: function)) {
    case .failure(let error): return .failure(error)
    case .success(let granted): memory = granted
    }
    guard memory.region.count >= configuration.regionBytes(function: function),
      let client = UsbDeviceRingClient(ring: memory.ring.words)
    else {
      environment.released()
      return .failure(.invalidRequest("the session memory is not a ring pair and a region"))
    }
    let stream: UsbBluetoothStream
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
      let driver = UsbBluetoothDriver(
        function: function, configuration: configuration, client: client, region: memory.region,
        stream: stream.words)
    else {
      usb.close(session: session)
      environment.released()
      return .failure(.invalidRequest("the stream is not a fresh ring pair"))
    }
    let log = context.log()
    let core = UsbBluetoothCore(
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
    let endpoint = UsbBluetoothTransportEndpoint(
      core: core,
      description: BluetoothTransportDescription(
        dataPacketBytes: registration.dataPacketBytes,
        voice: registration.voiceSettings.isEmpty
          ? nil
          : BluetoothVoiceDescription(
            settings: registration.voiceSettings,
            packetBytes: BluetoothPacketKind.synchronous.largestPacketBytes)))
    if usb.device.configuration.remoteWakeup {
      context.setProperty(key: "power.wakeCapable", value: .bool(true))
    }
    if case .failure(let error) = context.register(
      node: own, implementation: endpoint, as: BluetoothFamily.self)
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
      environment.transportChanged()
    }
    return .success(())
  }

  /// Every suspended state is the same to the controller: its transfers
  /// come off the bus, so the USB core can suspend the device, and packets
  /// the service sends meanwhile wait.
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

  /// Takes the controller's transfers off the bus; the endpoint answers
  /// `deviceRemoved` from here on.
  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else { return .success(()) }
    switch core.phase() {
    case .running:
      _ = core.move(from: .running, to: .leaving, { $0.suspend() })
    case .suspended:
      _ = core.move(from: .suspended, to: .leaving, { _ in UsbBluetoothService() })
    default: break
    }
    environment.transportChanged()
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard let core = running.withLock({ $0 }) else { return "not started" }
    return core.summary()
  }
}
