// The USB CCID class driver as a DeviceKit driver (DeviceKit.md sections
// 6.4, 14.4 and 17.4): the driver of the node of one CCID interface. It
// opens a `UsbDevice` session on that node, learns what is in the reader's
// slots with `UsbCcidDriver`, and registers `SmartCard` on the node.

import SmartCardDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

/// The memory of the `UsbDevice` session: a fresh A.4 ring pair of 64-byte
/// records and the transfer region, both shared with the USB host driver.
public struct UsbCcidSessionMemory: Sendable {
  public let ring: UsbRingMapping
  public let region: UsbTransferRegion
  public init(ring: UsbRingMapping, region: UsbTransferRegion) {
    self.ring = ring
    self.region = region
  }
}

/// What the driver's process gives the driver. The driver runtime
/// implements it. The mapping stays alive until `released()`.
public protocol UsbCcidEnvironment: Sendable {
  /// Memory for the session, the region at least `regionBytes` long.
  func sessionMemory(regionBytes: Int) -> Result<UsbCcidSessionMemory, DriverError>
  /// Waits on the driver's port for the USB host's signal that the session
  /// has completions, or until `milliseconds` pass; true when signalled.
  /// Used only while the function is brought up.
  func awaitSession(milliseconds: UInt32) -> Bool
  /// Call `deadlinePassed()` on the driver once, `milliseconds` from now
  /// and not sooner. A later call replaces an earlier one.
  func setDeadline(milliseconds: UInt32)
  /// A slot's state moved: the client looks again.
  func slotsChanged()
  /// The session is closed and its ring is not touched again.
  func released()
}

/// The driver's state, under one lock: `UsbCcidDriver` is one loop's.
final class UsbCcidCore: Sendable {
  enum Phase { case starting, running, suspended, leaving, stopped, failed, removed }

  struct State {
    var driver: UsbCcidDriver
    var phase = Phase.starting
    var failure: DriverError?
  }

  let usb: any UsbDeviceEndpoint
  let session: UInt16
  let environment: any UsbCcidEnvironment
  let log: any DriverLog
  let state: Mutex<State>

  init(
    usb: any UsbDeviceEndpoint, session: UInt16, environment: any UsbCcidEnvironment,
    log: any DriverLog, driver: consuming sending UsbCcidDriver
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
  func turn(deadline: Bool = true, _ step: (UsbCcidDriver, inout Phase) -> UsbCcidService)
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
      let result = step(state.driver, &state.phase)
      owed.host = result.notifyHost
      owed.client = result.notifyClient
      owed.wait = result.wait
      for event in result.events {
        switch event {
        case .ready:
          if state.phase == .starting { state.phase = .running }
          owed.messages.append((.info, "reader ready"))
        case .failed(let error):
          state.phase = .failed
          state.failure = error
          owed.client = true
          owed.messages.append((.error, "reader given up: \(error)"))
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
    if owed.client, deadline { environment.slotsChanged() }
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
      let level: String
      switch driver.function.level {
      case .character: level = "character"
      case .tpdu: level = "TPDU"
      case .shortAPDU: level = "short APDU"
      case .extendedAPDU: level = "extended APDU"
      }
      let counters = driver.counters
      return "\(phase), \(driver.function.slots) slots, \(level) level"
        + ", messages of \(driver.messageBytes) bytes"
        + ", \(counters.commands) commands answered, \(counters.commandsLost) lost"
        + ", \(counters.strays) stray answers, \(counters.blockRetries) blocks repeated"
        + ", \(counters.hardwareErrors) hardware errors"
    }
  }
}

/// The `SmartCard` endpoint of the reader.
public final class UsbCcidReaderEndpoint: SmartCardReaderEndpoint {
  private let core: UsbCcidCore
  public let description: SmartCardReaderDescription

  init(core: UsbCcidCore, description: SmartCardReaderDescription) {
    self.core = core
    self.description = description
  }

  private func gone(_ phase: UsbCcidCore.Phase) -> DriverError {
    switch phase {
    case .failed: return .deviceNotResponding
    default: return .deviceRemoved
    }
  }

  private func ask<Answer>(
    _ step: (UsbCcidDriver, inout UsbCcidService) -> Result<Answer, DriverError>
  ) -> Result<Answer, DriverError> {
    var answer: Result<Answer, DriverError>?
    if core.phase() == .leaving { return .failure(.deviceRemoved) }
    let phase = core.turn { driver, _ in
      var result = UsbCcidService()
      answer = step(driver, &result)
      return result
    }.phase
    if let answer { return answer }
    return .failure(gone(phase))
  }

  public func state(slot: UInt8) -> Result<SmartCardSlotState, DriverError> {
    ask { driver, _ in driver.slotState(slot) }
  }
  public func powerOn(slot: UInt8) -> Result<Void, DriverError> {
    ask { $0.powerOn(slot: slot, &$1) }
  }
  public func powerOff(slot: UInt8) -> Result<Void, DriverError> {
    ask { $0.powerOff(slot: slot, &$1) }
  }
  public func transmit(slot: UInt8, apdu: [UInt8]) -> Result<Void, DriverError> {
    ask { $0.transmit(slot: slot, apdu: apdu, &$1) }
  }
  public func takeResponse(slot: UInt8) -> Result<[UInt8]?, DriverError> {
    ask { driver, _ in driver.takeResponse(slot: slot) }
  }
  public func enterPIN(slot: UInt8, operation: SmartCardPINOperation) -> Result<Void, DriverError> {
    ask { $0.enterPIN(slot: slot, operation: operation, &$1) }
  }
  public func cancel(slot: UInt8) -> Result<Void, DriverError> {
    ask { $0.cancel(slot: slot, &$1) }
  }
}

/// The driver of one CCID interface's node. The process's port loop calls
/// `sessionSignalled()` when the USB host signals the session and
/// `deadlinePassed()` when the time asked of the environment has passed.
public final class UsbCcidNodeDriver: Driver {
  private let environment: any UsbCcidEnvironment
  private let configuration: UsbCcidConfiguration
  private let running = Mutex<UsbCcidCore?>(nil)

  /// How long a reader may take to come up, in the slices the environment
  /// is asked to wait for.
  private static let bringUpSliceMilliseconds: UInt32 = 100
  private static let bringUpSlices = 50

  public init(
    environment: any UsbCcidEnvironment,
    configuration: UsbCcidConfiguration = UsbCcidConfiguration()
  ) {
    self.environment = environment
    self.configuration = configuration
  }

  public static var manifestEntry: DriverManifestEntry { UsbCcidDriver.manifestEntry }

  /// The interface number of a node that is a CCID interface.
  private static func interface(of node: NodeInfo) -> UInt8? {
    guard
      node.properties["usb.interfaceClass"]?.numeric == UInt64(UsbCcidFunction.interfaceClass),
      let number = node.properties["usb.interfaceNumber"]?.numeric, number <= 0xff
    else { return nil }
    return UInt8(number)
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.interface(of: node) == nil ? .decline("node is not a smart card interface") : .accept(0)
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let number = Self.interface(of: node) else {
      return .failure(.unsupported("node is not a smart card interface"))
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
      let function = UsbCcidFunction(
        configuration: device.configuration, descriptors: device.configurationBytes,
        interface: number)
    else {
      return .failure(.unsupported("the interface has no usable CCID descriptor"))
    }
    guard function.level != .character else {
      return .failure(.unsupported("the reader leaves the card's characters to the host"))
    }
    if case .interfaces(let reach) = usb.scope, !function.interfaces.isSubset(of: reach) {
      return .failure(.unsupported("the node does not reach the interface"))
    }

    let regionBytes = UsbCcidDriver.regionBytes(function: function, configuration: configuration)
    let memory: UsbCcidSessionMemory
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
      let driver = UsbCcidDriver(
        function: function, configuration: configuration, client: client, region: memory.region)
    else {
      usb.close(session: session)
      environment.released()
      return .failure(.invalidRequest("the configuration does not fit the reader"))
    }
    let log = context.log()
    let core = UsbCcidCore(
      usb: usb, session: session, environment: environment, log: log, driver: driver)

    // Bring-up: each slot is asked what it holds, every question after
    // the answer to the one before. A reader that does not answer one is
    // given up by the driver's own count of lost commands.
    var (phase, wait) = core.turn(deadline: false) { driver, _ in driver.start() }
    var slices = 0
    var quiet: UInt32 = 0
    var limit = wait
    // Every slot may use up its share of the commands a reader may lose.
    let sliceLimit = Self.bringUpSlices * max(1, function.slots)
    while phase == .starting, slices < sliceLimit {
      if environment.awaitSession(milliseconds: Self.bringUpSliceMilliseconds) {
        (phase, wait) = core.turn(deadline: false) { driver, _ in driver.service() }
        if let wait {
          limit = wait
          quiet = 0
        }
        continue
      }
      slices += 1
      quiet += Self.bringUpSliceMilliseconds
      if let asked = limit, quiet >= asked {
        (phase, wait) = core.turn(deadline: false) { driver, _ in driver.deadlinePassed() }
        limit = wait
        quiet = 0
      } else {
        (phase, wait) = core.turn(deadline: false) { driver, _ in driver.service() }
        if let wait {
          limit = wait
          quiet = 0
        }
      }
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
    let endpoint = UsbCcidReaderEndpoint(
      core: core,
      description: SmartCardReaderDescription(
        vendor: UInt32(device.descriptor.vendor), product: UInt32(device.descriptor.product),
        slots: UInt8(clamping: function.slots),
        extendedLengths: function.level != .shortAPDU,
        pinVerification: function.pinVerification, pinModification: function.pinModification))
    if case .failure(let error) = context.register(
      node: own, implementation: endpoint, as: SmartCardFamily.self)
    {
      _ = core.close(to: .stopped)
      return .failure(error)
    }
    running.withLock { $0 = core }
    // The wait the last bring-up turn asked for was not handed on.
    if let limit { environment.setDeadline(milliseconds: limit) }
    log.write(
      level: .info, category: "lifecycle",
      message: "started: " + core.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// The USB host put completions on the session's ring.
  public func sessionSignalled() {
    guard let core = running.withLock({ $0 }) else { return }
    core.turn { driver, _ in driver.service() }
  }

  /// The time asked for with `setDeadline` has passed.
  public func deadlinePassed() {
    guard let core = running.withLock({ $0 }) else { return }
    core.turn { driver, _ in driver.deadlinePassed() }
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    let taken = running.withLock { running in
      let core = running
      running = nil
      return core
    }
    guard let core = taken else { return .success(()) }
    if reason == .removed { core.turn { driver, _ in driver.deviceLeft() } }
    if core.close(to: reason == .removed ? .removed : .stopped) { environment.slotsChanged() }
    return .success(())
  }

  /// Takes the reader's transfers off the bus so that the device can be
  /// suspended. A card keeps no promise across it: `resume` asks the
  /// reader anew. Refused while a slot has an operation under way.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    var answer: Result<Void, DriverError> = .failure(.invalidRequest("driver is not running"))
    let phase = core.turn { driver, phase in
      var result = UsbCcidService()
      guard phase == .running else { return result }
      if driver.suspend(&result) {
        phase = .suspended
        answer = .success(())
      } else {
        answer = .failure(.invalidRequest("a card operation is under way"))
      }
      return result
    }.phase
    switch phase {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    default: return answer
    }
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    var answer: Result<Void, DriverError> = .failure(.invalidRequest("driver is not suspended"))
    let phase = core.turn { driver, phase in
      guard phase == .suspended else { return UsbCcidService() }
      phase = .running
      answer = .success(())
      return driver.resume()
    }.phase
    switch phase {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    default: return answer
    }
  }

  /// The endpoint answers `deviceRemoved` from here on, unless a slot has
  /// an operation under way, which is left to end.
  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else { return .success(()) }
    let moved = core.state.withLock { state in
      guard state.phase == .running || state.phase == .suspended else { return false }
      guard !state.driver.isOperating else { return false }
      state.phase = .leaving
      return true
    }
    if moved { environment.slotsChanged() }
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard let core = running.withLock({ $0 }) else { return "not started" }
    return core.summary()
  }
}
