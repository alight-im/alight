// The USB audio class driver as a DeviceKit driver (DeviceKit.md sections
// 6.4, 13.1 and 15): the driver of the node of a function's AudioControl
// interface. It opens a `UsbDevice` session on that node, brings the
// function up with `UsbAudioDriver`, and once the function has said what
// its clocks and controls can do publishes one child node for each stream
// and registers `Audio` on it.

import AudioDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

/// The memory of the `UsbDevice` session: a fresh A.4 ring pair of 64-byte
/// records and the transfer region, both shared with the USB host driver.
public struct UsbAudioSessionMemory: Sendable {
  public let ring: UsbRingMapping
  public let region: UsbTransferRegion
  public init(ring: UsbRingMapping, region: UsbTransferRegion) {
    self.ring = ring
    self.region = region
  }
}

/// What the function's streams are given, one entry for each in their
/// order: the ring pair and sample buffer shared with the endpoint's client.
public struct UsbAudioStreams: @unchecked Sendable {
  public let memory: [UsbAudioStreamMemory]
  public init(memory: [UsbAudioStreamMemory]) { self.memory = memory }
}

/// What the driver's process gives the driver. The driver runtime
/// implements it. Every mapping stays alive until `released()`.
public protocol UsbAudioEnvironment: Sendable {
  /// Memory for the session, the region at least `regionBytes` long.
  func sessionMemory(regionBytes: Int) -> Result<UsbAudioSessionMemory, DriverError>
  /// Memory for `streams` streams, their rings of `backlog` records.
  func streams(_ streams: [UsbAudioStream], backlog: Int) -> Result<UsbAudioStreams, DriverError>
  /// The monotonic clock, in nanoseconds.
  func now() -> UInt64
  /// Waits on the driver's port for the USB host's signal that the session
  /// has completions, or until `milliseconds` pass. Used only while the
  /// function is brought up.
  func awaitSession(milliseconds: UInt32) -> Bool
  /// The client of stream `stream` sleeps on it and has something to take,
  /// room to send, or a period's position to read: wake it.
  func signalClient(stream: Int)
  /// The endpoints went away: their clients ask anew.
  func endpointsChanged()
  /// The session is closed and no mapping is touched again.
  func released()
}

/// The driver's state, under one lock: `UsbAudioDriver` is one loop's.
final class UsbAudioCore: Sendable {
  enum Phase { case starting, running, suspended, leaving, stopped, failed, removed }

  struct State {
    var driver: UsbAudioDriver
    var phase = Phase.starting
    var failure: DriverError?
    /// The nodes of the streams, once published.
    var children: [NodeHandle] = []
  }

  let usb: any UsbDeviceEndpoint
  let session: UInt16
  let environment: any UsbAudioEnvironment
  let context: DriverContext
  let log: any DriverLog
  let state: Mutex<State>

  init(
    usb: any UsbDeviceEndpoint, session: UInt16, environment: any UsbAudioEnvironment,
    context: DriverContext, driver: consuming sending UsbAudioDriver
  ) {
    self.usb = usb
    self.session = session
    self.environment = environment
    self.context = context
    log = context.log()
    state = Mutex(State(driver: driver))
  }

  /// One step of the function, then what it owes its peers. Returns the
  /// phase afterwards.
  @discardableResult
  func turn(_ step: (UsbAudioDriver) -> UsbAudioService) -> Phase {
    struct Owed {
      var host = false
      var clients: Set<Int> = []
      var orphans: [NodeHandle] = []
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
      owed.clients = result.notifyClients.union(result.periodElapsed)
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
      if owed.changed {
        // The streams are no endpoints any more: their nodes go.
        owed.orphans = state.children
        state.children = []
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
    for stream in owed.clients.sorted() { environment.signalClient(stream: stream) }
    for child in owed.orphans { context.unpublish(child: child) }
    if owed.changed { environment.endpointsChanged() }
    return owed.phase
  }

  func service() -> Phase {
    let now = environment.now()
    return turn { $0.service(now: now) }
  }

  func phase() -> Phase { state.withLock { $0.phase } }

  /// Moves between running and a quiet phase. Nil when the driver is in
  /// neither `from` phase.
  func move(from: Phase, to: Phase, _ step: (UsbAudioDriver) -> UsbAudioService) -> Phase? {
    let moved = state.withLock { state in
      guard state.phase == from else { return false }
      state.phase = to
      return true
    }
    guard moved else { return nil }
    return turn(step)
  }

  /// Ends the driver's use of the session and takes the streams' nodes
  /// away. True when this call ended it.
  func close(to phase: Phase) -> Bool {
    let (was, children): (Phase, [NodeHandle]) = state.withLock { state in
      let was = state.phase
      switch was {
      case .stopped: break
      case .removed, .failed: if phase == .stopped { state.phase = .stopped }
      default: state.phase = phase
      }
      let children = state.children
      state.children = []
      return (was, children)
    }
    guard was != .stopped else { return false }
    for child in children { context.unpublish(child: child) }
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
      var text = phase
      for (index, shape) in state.driver.function.streams.enumerated() {
        guard let endpoint = state.driver.endpointState(index) else { continue }
        let stream: String
        switch endpoint.stream {
        case .closed: stream = "closed"
        case .stopped: stream = "stopped"
        case .running: stream = "running"
        }
        text += "; \(shape.direction == .playback ? "playback" : "capture") \(stream)"
        if let format = endpoint.format { text += " at \(format.rate) Hz" }
        text += ", frames \(endpoint.counters.frames), silent \(endpoint.counters.silentFrames)"
          + ", packet errors \(endpoint.counters.packetErrors)"
          + ", records refused \(endpoint.counters.recordsRefused)"
      }
      return text
    }
  }
}

/// The `Audio` endpoint of one stream of the function.
public final class UsbAudioStreamEndpoint: AudioEndpoint {
  private let core: UsbAudioCore
  private let index: Int
  public let description: AudioEndpointDescription

  init(core: UsbAudioCore, index: Int, description: AudioEndpointDescription) {
    self.core = core
    self.index = index
    self.description = description
  }

  private func gone(_ phase: UsbAudioCore.Phase) -> DriverError? {
    switch phase {
    case .starting, .running, .suspended: return nil
    case .failed: return .deviceNotResponding
    case .leaving, .stopped, .removed: return .deviceRemoved
    }
  }

  public func state() -> Result<AudioEndpointState, DriverError> {
    core.state.withLock { state in
      if let error = gone(state.phase) { return .failure(error) }
      guard let endpoint = state.driver.endpointState(index) else {
        return .failure(.deviceRemoved)
      }
      return .success(endpoint)
    }
  }

  public func streamWaiting() -> Result<Void, DriverError> {
    if let error = gone(core.service()) { return .failure(error) }
    return .success(())
  }
}

/// The driver of one USB audio function's node. The process's port loop
/// calls `sessionSignalled()` when the USB host signals the session.
public final class UsbAudioNodeDriver: Driver {
  private let environment: any UsbAudioEnvironment
  private let configuration: UsbAudioConfiguration
  private let running = Mutex<UsbAudioCore?>(nil)

  /// How long a function may take to come up, in the slices the
  /// environment is asked to wait for.
  private static let bringUpSliceMilliseconds: UInt32 = 100
  private static let bringUpSlices = 50
  /// More completions than any bring-up produces: a device that keeps
  /// answering without ever becoming ready is given up.
  private static let bringUpTurns = 4096

  public init(
    environment: any UsbAudioEnvironment,
    configuration: UsbAudioConfiguration = UsbAudioConfiguration()
  ) {
    self.environment = environment
    self.configuration = configuration
  }

  public static var manifestEntry: DriverManifestEntry { UsbAudioDriver.manifestEntry }

  /// The interface number of a node that is an AudioControl interface.
  private static func interface(of node: NodeInfo) -> UInt8? {
    guard node.properties["usb.interfaceClass"]?.numeric == 1,
      node.properties["usb.interfaceSubclass"]?.numeric == 1,
      let number = node.properties["usb.interfaceNumber"]?.numeric, number <= 0xff
    else { return nil }
    return UInt8(number)
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.interface(of: node) == nil
      ? .decline("node is not an AudioControl interface") : .accept(0)
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let number = Self.interface(of: node) else {
      return .failure(.unsupported("node is not an AudioControl interface"))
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
    // of it: the streaming interfaces are the function's as much as this
    // one.
    guard
      let function = UsbAudioFunction(
        configuration: usb.device.configuration, bytes: usb.device.configurationBytes,
        controlInterface: number)
    else {
      return .failure(.unsupported("the interface describes no audio function this driver runs"))
    }
    if case .interfaces(let reach) = usb.scope, !function.interfaces.isSubset(of: reach) {
      return .failure(.unsupported("the node does not reach the function's streaming interfaces"))
    }

    let regionBytes = UsbAudioDriver.regionBytes(
      function: function, speed: usb.device.speed, configuration: configuration)
    let memory: UsbAudioSessionMemory
    switch environment.sessionMemory(regionBytes: regionBytes) {
    case .failure(let error): return .failure(error)
    case .success(let granted): memory = granted
    }
    guard memory.region.count >= regionBytes,
      let client = UsbDeviceRingClient(ring: memory.ring.words)
    else {
      environment.released()
      return .failure(.invalidRequest("the session memory is not a ring pair and a region"))
    }
    let streams: UsbAudioStreams
    switch environment.streams(function.streams, backlog: configuration.streamBacklog) {
    case .failure(let error):
      environment.released()
      return .failure(error)
    case .success(let granted): streams = granted
    }
    let session: UInt16
    switch usb.open(ring: memory.ring, region: memory.region) {
    case .failure(let error):
      environment.released()
      return .failure(error)
    case .success(let opened): session = opened
    }
    guard
      let driver = UsbAudioDriver(
        function: function, speed: usb.device.speed, configuration: configuration,
        client: client, region: memory.region, memory: streams.memory)
    else {
      usb.close(session: session)
      environment.released()
      return .failure(
        .invalidRequest("the streams' memory is not a fresh ring pair and a buffer each"))
    }
    let core = UsbAudioCore(
      usb: usb, session: session, environment: environment, context: context, driver: driver)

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
      phase = core.service()
    }
    let descriptions = core.state.withLock { $0.driver.descriptions }
    guard phase == .running, descriptions.count == function.streams.count else {
      let error: DriverError
      switch phase {
      case .removed: error = .deviceRemoved
      case .failed: error = core.state.withLock { $0.failure } ?? .deviceNotResponding
      default: error = .deviceNotResponding
      }
      _ = core.close(to: .stopped)
      return .failure(error)
    }

    // One node for each stream, `Audio` on it.
    for (index, description) in descriptions.enumerated() {
      let shape = function.streams[index]
      let published = context.publish(
        child: NodeDescriptionInput(
          name: description.direction == .playback ? "playback" : "capture",
          busLocalAddress: [shape.interface],
          properties: [
            "audio.direction": .string(
              description.direction == .playback ? "playback" : "capture"),
            "audio.streamingInterface": .u64(UInt64(shape.interface)),
          ]))
      let child: NodeHandle
      switch published {
      case .failure(let error):
        _ = core.close(to: .stopped)
        return .failure(error)
      case .success(let handle): child = handle
      }
      core.state.withLock { $0.children.append(child) }
      let endpoint = UsbAudioStreamEndpoint(core: core, index: index, description: description)
      if case .failure(let error) = context.register(
        node: child, implementation: endpoint, as: AudioFamily.self)
      {
        _ = core.close(to: .stopped)
        return .failure(error)
      }
    }
    // The device may have gone while its nodes were published.
    switch core.phase() {
    case .running: break
    case .removed:
      _ = core.close(to: .stopped)
      return .failure(.deviceRemoved)
    default:
      _ = core.close(to: .stopped)
      return .failure(.deviceNotResponding)
    }
    running.withLock { $0 = core }
    core.log.write(
      level: .info, category: "lifecycle",
      message: "started: " + core.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// The USB host put completions on the session's ring.
  public func sessionSignalled() {
    guard let core = running.withLock({ $0 }) else { return }
    _ = core.service()
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    let taken = running.withLock { running in
      let core = running
      running = nil
      return core
    }
    guard let core = taken else { return .success(()) }
    if core.close(to: reason == .removed ? .removed : .stopped) {
      environment.endpointsChanged()
    }
    return .success(())
  }

  /// Every suspended state is the same to the function: its transfers come
  /// off the bus, so the USB core can suspend the device. Streams stand
  /// still meanwhile and their clients' requests wait.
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

  /// Takes the function's transfers off the bus; the endpoints answer
  /// `deviceRemoved` from here on.
  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else { return .success(()) }
    switch core.phase() {
    case .running:
      _ = core.move(from: .running, to: .leaving, { $0.suspend() })
    case .suspended:
      _ = core.move(from: .suspended, to: .leaving, { _ in UsbAudioService() })
    default: break
    }
    environment.endpointsChanged()
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard let core = running.withLock({ $0 }) else { return "not started" }
    return core.summary()
  }
}
