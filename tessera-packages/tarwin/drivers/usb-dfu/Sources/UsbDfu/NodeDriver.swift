// The USB DFU class driver as a DeviceKit driver (DeviceKit.md sections
// 6.4, 15 and 17.4): the driver of the node of one DFU interface. It opens
// a `UsbDevice` session on that node, asks the interface where it stands
// with `UsbDfuDriver`, and registers `FirmwareUpdate` on the node.

import FirmwareUpdateDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

/// The memory of the `UsbDevice` session: a fresh A.4 ring pair of 64-byte
/// records and the transfer region, both shared with the USB host driver.
public struct UsbDfuSessionMemory: Sendable {
  public let ring: UsbRingMapping
  public let region: UsbTransferRegion
  public init(ring: UsbRingMapping, region: UsbTransferRegion) {
    self.ring = ring
    self.region = region
  }
}

/// What the driver's process gives the driver. The driver runtime
/// implements it. The mapping stays alive until `released()`.
public protocol UsbDfuEnvironment: Sendable {
  /// Memory for the session, the region at least `regionBytes` long.
  func sessionMemory(regionBytes: Int) -> Result<UsbDfuSessionMemory, DriverError>
  /// Waits on the driver's port for the USB host's signal that the session
  /// has completions, or until `milliseconds` pass; true when signalled.
  /// Used only while the function is brought up.
  func awaitSession(milliseconds: UInt32) -> Bool
  /// Call `deadlinePassed()` on the driver once, `milliseconds` from now
  /// and not sooner. A later call replaces an earlier one.
  func setDeadline(milliseconds: UInt32)
  /// The update's state moved, or its `write` or `read` has something new
  /// to offer: the client looks again.
  func updateChanged()
  /// The session is closed and its ring is not touched again.
  func released()
}

/// The driver's state, under one lock: `UsbDfuDriver` is one loop's.
final class UsbDfuCore: Sendable {
  enum Phase { case starting, running, suspended, leaving, stopped, failed, removed }

  struct State {
    var driver: UsbDfuDriver
    var phase = Phase.starting
    var failure: DriverError?
  }

  let usb: any UsbDeviceEndpoint
  let session: UInt16
  let environment: any UsbDfuEnvironment
  let log: any DriverLog
  let state: Mutex<State>

  init(
    usb: any UsbDeviceEndpoint, session: UInt16, environment: any UsbDfuEnvironment,
    log: any DriverLog, driver: consuming sending UsbDfuDriver
  ) {
    self.usb = usb
    self.session = session
    self.environment = environment
    self.log = log
    state = Mutex(State(driver: driver))
  }

  /// One step of the function, then what it owes its peers. Returns the
  /// phase afterwards and the wait the function asked for.
  @discardableResult
  func turn(deadline: Bool = true, _ step: (UsbDfuDriver) -> UsbDfuService)
    -> (phase: Phase, wait: UInt32?)
  {
    struct Owed {
      var host = false
      var client = false
      var wait: UInt32?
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
      owed.wait = result.wait
      for event in result.events {
        switch event {
        case .ready:
          if state.phase == .starting { state.phase = .running }
          owed.messages.append((.info, "function ready"))
        case .failed(let error):
          state.phase = .failed
          state.failure = error
          owed.client = true
          owed.messages.append((.error, "function given up: \(error)"))
        case .removed:
          state.phase = .removed
          owed.client = true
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
    if deadline, let wait = owed.wait { environment.setDeadline(milliseconds: wait) }
    // While the function is brought up nobody holds its endpoint.
    if owed.client, deadline { environment.updateChanged() }
    return (owed.phase, owed.wait)
  }

  func phase() -> Phase { state.withLock { $0.phase } }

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
      let driver = state.driver
      let mode = driver.function.mode == .runtime ? "runtime" : "upgrade"
      return "\(phase), \(mode) mode, \(driver.phase), block \(driver.blockBytes) bytes"
        + ", written \(driver.bytesWritten) of \(driver.bytesExpected) bytes"
        + ", read \(driver.bytesRead) bytes"
    }
  }
}

/// The `FirmwareUpdate` endpoint of the interface.
public final class UsbDfuUpdateEndpoint: FirmwareUpdateEndpoint {
  private let core: UsbDfuCore
  public let description: FirmwareUpdateDescription

  init(core: UsbDfuCore, description: FirmwareUpdateDescription) {
    self.core = core
    self.description = description
  }

  private func gone(_ phase: UsbDfuCore.Phase) -> DriverError? {
    switch phase {
    case .starting, .running, .suspended: return nil
    case .failed: return .deviceNotResponding
    case .leaving, .stopped, .removed: return .deviceRemoved
    }
  }

  /// The state outlives the device: an update that ends with the device
  /// restarting is read from here after it left.
  public func state() -> Result<FirmwareUpdateState, DriverError> {
    core.state.withLock { state in
      let driver = state.driver
      return .success(
        FirmwareUpdateState(
          phase: driver.phase, bytesAccepted: driver.bytesAccepted,
          bytesWritten: driver.bytesWritten, bytesExpected: driver.bytesExpected,
          bytesRead: driver.bytesRead))
    }
  }

  private func ask<Answer>(
    _ step: (UsbDfuDriver, inout UsbDfuService) -> Result<Answer, DriverError>
  ) -> Result<Answer, DriverError> {
    var answer: Result<Answer, DriverError>?
    if core.phase() == .leaving { return .failure(.deviceRemoved) }
    let phase = core.turn { driver in
      var result = UsbDfuService()
      answer = step(driver, &result)
      return result
    }.phase
    if let answer { return answer }
    return .failure(gone(phase) ?? .deviceRemoved)
  }

  public func prepare() -> Result<Void, DriverError> { ask { $0.prepare(&$1) } }
  public func beginWrite(target: UInt8, bytes: UInt64) -> Result<Void, DriverError> {
    ask { $0.beginWrite(target: target, bytes: bytes, &$1) }
  }
  public func write(_ bytes: [UInt8]) -> Result<Int, DriverError> { ask { $0.write(bytes, &$1) } }
  public func beginRead(target: UInt8) -> Result<Void, DriverError> {
    ask { $0.beginRead(target: target, &$1) }
  }
  public func read(atMost: Int) -> Result<[UInt8], DriverError> {
    ask { $0.read(atMost: atMost, &$1) }
  }
  public func cancel() -> Result<Void, DriverError> { ask { $0.cancel(&$1) } }
}

/// The driver of one DFU interface's node. The process's port loop calls
/// `sessionSignalled()` when the USB host signals the session and
/// `deadlinePassed()` when the time asked of the environment has passed.
public final class UsbDfuNodeDriver: Driver {
  private let environment: any UsbDfuEnvironment
  private let configuration: UsbDfuConfiguration
  private let running = Mutex<UsbDfuCore?>(nil)

  /// How long a function may take to come up, in the slices the
  /// environment is asked to wait for.
  private static let bringUpSliceMilliseconds: UInt32 = 100
  private static let bringUpSlices = 50
  /// More completions than any bring-up produces: a device that keeps
  /// answering without ever becoming ready is given up.
  private static let bringUpTurns = 1024

  public init(
    environment: any UsbDfuEnvironment, configuration: UsbDfuConfiguration = UsbDfuConfiguration()
  ) {
    self.environment = environment
    self.configuration = configuration
  }

  public static var manifestEntry: DriverManifestEntry { UsbDfuDriver.manifestEntry }

  /// The interface number of a node that is a DFU interface.
  private static func interface(of node: NodeInfo) -> UInt8? {
    guard
      node.properties["usb.interfaceClass"]?.numeric == UInt64(UsbDfuFunction.interfaceClass),
      node.properties["usb.interfaceSubclass"]?.numeric == UInt64(UsbDfuFunction.interfaceSubclass),
      let number = node.properties["usb.interfaceNumber"]?.numeric, number <= 0xff
    else { return nil }
    return UInt8(number)
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.interface(of: node) == nil ? .decline("node is not a DFU interface") : .accept(0)
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let number = Self.interface(of: node) else {
      return .failure(.unsupported("node is not a DFU interface"))
    }
    guard let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("device node has no handle"))
    }
    let usb: any UsbDeviceEndpoint
    switch await context.connect(node: own, as: UsbDeviceFamily.self) {
    case .failure(let error): return .failure(error)
    case .success(let endpoint): usb = endpoint
    }
    let device = usb.device
    guard
      let function = UsbDfuFunction(
        configuration: device.configuration, descriptors: device.configurationBytes,
        interface: number)
    else {
      return .failure(.unsupported("the interface has no DFU functional descriptor"))
    }
    if case .interfaces(let reach) = usb.scope, !function.interfaces.isSubset(of: reach) {
      return .failure(.unsupported("the node does not reach the interface"))
    }

    let regionBytes = UsbDfuDriver.regionBytes(function: function, configuration: configuration)
    let memory: UsbDfuSessionMemory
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
    let session: UInt16
    switch usb.open(ring: memory.ring, region: memory.region) {
    case .failure(let error):
      environment.released()
      return .failure(error)
    case .success(let opened): session = opened
    }
    guard
      let driver = UsbDfuDriver(
        function: function, configuration: configuration, client: client, region: memory.region)
    else {
      usb.close(session: session)
      environment.released()
      return .failure(.invalidRequest("the configuration does not fit the function"))
    }
    let log = context.log()
    let core = UsbDfuCore(
      usb: usb, session: session, environment: environment, log: log, driver: driver)

    // Bring-up: every step continues from a completion of the one before,
    // or from the end of a wait the device asked for.
    var (phase, wait) = core.turn(deadline: false) { $0.start() }
    var slices = 0
    var turns = 0
    while phase == .starting, slices < Self.bringUpSlices, turns < Self.bringUpTurns {
      if let milliseconds = wait {
        // The device is busy with what it was doing before; a signal
        // meanwhile announces nothing, as nothing is on the bus.
        // The wait is over when that long passed without one.
        var signals = 0
        while environment.awaitSession(milliseconds: milliseconds), signals < 16 { signals += 1 }
        slices += 1
        (phase, wait) = core.turn(deadline: false) { $0.deadlinePassed() }
        continue
      }
      if environment.awaitSession(milliseconds: Self.bringUpSliceMilliseconds) {
        turns += 1
      } else {
        slices += 1
      }
      (phase, wait) = core.turn(deadline: false) { $0.service() }
    }
    guard phase == .running else {
      let error: DriverError
      switch phase {
      case .removed: error = .deviceRemoved
      case .failed: error = core.state.withLock { $0.failure } ?? .deviceNotResponding
      default: error = .deviceNotResponding
      }
      _ = core.close(to: .stopped)
      return .failure(error)
    }
    let endpoint = UsbDfuUpdateEndpoint(
      core: core,
      description: FirmwareUpdateDescription(
        path: "usb-dfu", mode: function.mode == .runtime ? .application : .update,
        vendor: UInt32(device.descriptor.vendor), product: UInt32(device.descriptor.product),
        revision: UInt32(device.descriptor.deviceVersion),
        targets: UInt8(clamping: function.mode == .runtime ? 0 : function.settings.count),
        canWrite: function.canDownload, canRead: function.canUpload))
    if case .failure(let error) = context.register(
      node: own, implementation: endpoint, as: FirmwareUpdateFamily.self)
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

  /// The time asked for with `setDeadline` has passed.
  public func deadlinePassed() {
    guard let core = running.withLock({ $0 }) else { return }
    core.turn { $0.deadlinePassed() }
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    let taken = running.withLock { running in
      let core = running
      running = nil
      return core
    }
    guard let core = taken else { return .success(()) }
    // What the update came to is read from the endpoint afterwards: a
    // device that left with its image whole has it.
    if reason == .removed { core.turn { $0.deviceLeft() } }
    if core.close(to: reason == .removed ? .removed : .stopped) { environment.updateChanged() }
    return .success(())
  }

  /// The function keeps nothing on the bus between operations, so a
  /// suspended state only holds new ones back. An update under way is not
  /// interrupted: the suspend is refused.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    return core.state.withLock { state in
      switch state.phase {
      case .removed: return .failure(.deviceRemoved)
      case .failed: return .failure(.deviceNotResponding)
      case .running: break
      default: return .failure(.invalidRequest("driver is not running"))
      }
      guard state.driver.quiesce() else {
        return .failure(.invalidRequest("a firmware update is under way"))
      }
      state.phase = .suspended
      return .success(())
    }
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return core.state.withLock { state in
      switch state.phase {
      case .removed: return .failure(.deviceRemoved)
      case .failed: return .failure(.deviceNotResponding)
      case .suspended: break
      default: return .failure(.invalidRequest("driver is not suspended"))
      }
      state.driver.unquiesce()
      state.phase = .running
      return .success(())
    }
  }

  /// The endpoint answers `deviceRemoved` from here on. An update under
  /// way goes on until the device is gone: stopping it half-way would
  /// leave the device without firmware where waiting may not.
  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else { return .success(()) }
    let moved = core.state.withLock { state in
      guard state.phase == .running || state.phase == .suspended else { return false }
      guard !state.driver.isOperating else { return false }
      state.phase = .leaving
      return true
    }
    if moved { environment.updateChanged() }
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard let core = running.withLock({ $0 }) else { return "not started" }
    return core.summary()
  }
}
