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
  /// Call `deadlinePassed()` on the driver once, `milliseconds` from now,
  /// not sooner. A later `setDeadline` replaces one that has not fired:
  /// the replaced call never happens, so the one `deadlinePassed` that
  /// arrives always belongs to the most recent deadline. A CP210x
  /// input-line poll and the end of a bridge's break hold are the only
  /// timed work.
  func setDeadline(milliseconds: UInt32)
  /// The port's client sleeps on the stream: wake it.
  func signalClient()
  /// The port went away: its client asks the endpoint anew.
  func portChanged()
  /// Every session is closed and neither ring nor region is touched
  /// again. Called once for the whole driver, however many sessions a
  /// multi-port chip took.
  func released()
}

/// The one environment deadline of the driver, shared out to the ports'
/// cores first come first served. A core's fire is delivered only to the
/// core whose wait it answers: a wait of one port never certifies toward
/// another's, so no break hold ends early and no poll runs early however
/// the ports' timed work interleaves, and every queued wait is asked of
/// the environment in the order it came once the waits ahead of it have
/// fired. One core may hold the line's timing at the cost of the others'
/// lateness, never of their exactness. The runtime's calls are the
/// driver's own serialized turns; the lock is for the asynchronous stop
/// crossing them.
final class UsbSerialDeadlineMux: @unchecked Sendable {
  private struct State {
    /// The cores with an outstanding logical wait, in the order they
    /// first asked; the head is the one the environment waits on.
    var order: [UInt8] = []
    /// Each waiting core's latest ask; a core that asks again before its
    /// wait fires replaces its own entry, never another's.
    var milliseconds: [UInt8: UInt32] = [:]
    /// The core the environment's outstanding wait belongs to.
    var firing: UInt8?
  }
  private let state = Mutex(State())
  private let environment: any UsbSerialEnvironment

  init(environment: any UsbSerialEnvironment) { self.environment = environment }

  /// The core asks for its wait. One the environment already holds for
  /// it is replaced there exactly, so the core's fire still belongs to
  /// the wait it last asked for; any other core's waits keep their order.
  func set(core: UInt8, milliseconds: UInt32) {
    var askEnvironment: UInt32?
    state.withLock { state in
      state.milliseconds[core] = milliseconds
      if state.firing == core {
        askEnvironment = milliseconds
      } else {
        if !state.order.contains(core) { state.order.append(core) }
        if state.firing == nil, let head = state.order.first {
          state.firing = head
          askEnvironment = state.milliseconds[head]
        }
      }
    }
    if let askEnvironment { environment.setDeadline(milliseconds: askEnvironment) }
  }

  /// Takes the fired wait out and names the core the fire belongs to;
  /// nil when no wait was outstanding, a fire the driver never asked
  /// for, which certifies nothing and is delivered to no one.
  func consumeFire() -> UInt8? {
    state.withLock { state in
      guard let owner = state.firing else { return nil }
      state.firing = nil
      state.milliseconds[owner] = nil
      if let at = state.order.firstIndex(of: owner) { state.order.remove(at: at) }
      return owner
    }
  }

  /// Asks the environment for the next core's wait once none is
  /// outstanding; called after the fire's delivery, when the cores have
  /// re-asked what they still owe.
  func pump() {
    var askEnvironment: UInt32?
    state.withLock { state in
      if state.firing == nil, let head = state.order.first {
        state.firing = head
        askEnvironment = state.milliseconds[head]
      }
    }
    if let askEnvironment { environment.setDeadline(milliseconds: askEnvironment) }
  }
}

/// The environment as one port's core sees it: everything the driver's
/// own except the deadline, which the multiplexer shares out between the
/// ports. Every other call is the shared environment's own.
final class UsbSerialCoreEnvironment: UsbSerialEnvironment, @unchecked Sendable {
  private let core: UInt8
  private let shared: any UsbSerialEnvironment
  private let deadlines: UsbSerialDeadlineMux

  init(core: UInt8, shared: any UsbSerialEnvironment, deadlines: UsbSerialDeadlineMux) {
    self.core = core
    self.shared = shared
    self.deadlines = deadlines
  }

  func sessionMemory(regionBytes: Int) -> Result<UsbSerialSessionMemory, DriverError> {
    shared.sessionMemory(regionBytes: regionBytes)
  }
  func stream(backlog: Int) -> Result<UsbSerialStream, DriverError> { shared.stream(backlog: backlog) }
  func awaitSession(milliseconds: UInt32) -> Bool { shared.awaitSession(milliseconds: milliseconds) }
  func setDeadline(milliseconds: UInt32) { deadlines.set(core: core, milliseconds: milliseconds) }
  func signalClient() { shared.signalClient() }
  func portChanged() { shared.portChanged() }
  func released() { shared.released() }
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
    if let wait = owed.wait { environment.setDeadline(milliseconds: wait) }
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
    // gone has nothing there. The environment's memory is the node
    // driver's to release, once every session of the device is closed.
    usb.close(session: session)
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

/// The driver of one serial device or function's node. An ACM function's
/// communication interface node and a single-port bridge chip's node serve
/// one port; a multi-port bridge chip's device node serves one port per
/// vendor interface, each on a session of its own and published as a child
/// node of the device's, because the chip's requests go to the device and
/// an interface's session may not send them. The process's port loop calls
/// `sessionSignalled()` when the USB host signals any session.
public final class UsbSerialNodeDriver: Driver {
  private let environment: any UsbSerialEnvironment
  private let configuration: UsbSerialConfiguration

  /// The started driver: one core per port, the children published for
  /// them, and the context they were published through.
  private struct Running {
    var cores: [UInt8: UsbSerialCore]
    var children: [NodeHandle]
    let deadlines: UsbSerialDeadlineMux
    let context: DriverContext
  }
  private let running = Mutex<Running?>(nil)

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
    /// A single-port bridge chip: its interface's node, or the device's
    /// when the chip's requests go to the device, where its port is the
    /// first interface.
    case bridge(UsbSerialBridge, interface: UInt8)
    /// A multi-port bridge chip's device node: every vendor interface of
    /// the chip is a port of the one driver.
    case bridgeMulti(UsbSerialBridge)
  }

  private static func subject(of node: NodeInfo) -> Subject? {
    let number = node.properties["usb.interfaceNumber"]?.numeric
    if let number, number > 0xff { return nil }
    if let vendor = node.properties["usb.vendor"]?.numeric, vendor <= 0xffff,
      let product = node.properties["usb.product"]?.numeric, product <= 0xffff,
      let bridge = UsbSerialBridge.known(vendor: UInt16(vendor), product: UInt16(product))
    {
      if bridge.ownsDevice {
        guard number == nil else { return nil }
        return bridge.multiport ? .bridgeMulti(bridge) : .bridge(bridge, interface: 0)
      }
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

  /// One port's core: its session memory, stream, session on the device
  /// and driver, cleaned up in reverse when any of them fails. The
  /// environment's memory is the caller's to release.
  private func openPort(
    _ function: UsbSerialFunction, memory: UsbSerialSessionMemory, usb: any UsbDeviceEndpoint,
    environment: any UsbSerialEnvironment, log: any DriverLog
  ) -> Result<UsbSerialCore, DriverError> {
    guard memory.region.count >= configuration.regionBytes,
      let client = UsbDeviceRingClient(ring: memory.ring.words)
    else {
      return .failure(.invalidRequest("the session memory is not a ring pair and a region"))
    }
    let stream: UsbSerialStream
    switch environment.stream(backlog: configuration.streamBacklog) {
    case .failure(let error): return .failure(error)
    case .success(let granted): stream = granted
    }
    let session: UInt16
    switch usb.open(ring: memory.ring, region: memory.region) {
    case .failure(let error): return .failure(error)
    case .success(let opened): session = opened
    }
    guard
      let driver = UsbSerialDriver(
        function: function, configuration: configuration, client: client, region: memory.region,
        stream: stream.words)
    else {
      usb.close(session: session)
      return .failure(.invalidRequest("the stream is not a fresh ring pair"))
    }
    return .success(
      UsbSerialCore(usb: usb, session: session, environment: environment, log: log, driver: driver))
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

    // The ports this node serves: one for a function or a single-port
    // chip, every vendor interface with a bulk pair for a multi-port chip.
    let functions: [UsbSerialFunction]
    let multiport: Bool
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
      functions = [found]
      multiport = false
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
      functions = [found]
      multiport = false
    case .bridgeMulti(let bridge):
      if case .interfaces = usb.scope {
        return .failure(.unsupported("the node does not reach the chip's device requests"))
      }
      // Every vendor interface with a bulk pair is a port, in interface
      // order. One the chip's generation rules do not parse is not a port
      // rather than a failure of the others.
      let found = usb.device.configuration.interfaces.filter {
        $0.alternateSetting == 0 && $0.interfaceClass == 0xff
      }.sorted { $0.number < $1.number }.compactMap {
        UsbSerialFunction(
          bridge: bridge, device: usb.device.descriptor,
          configuration: usb.device.configuration, interface: $0.number)
      }
      guard !found.isEmpty else {
        return .failure(.unsupported("the chip has no port this driver speaks to"))
      }
      functions = found
      multiport = true
    }
    for function in functions {
      if case .interfaces(let reach) = usb.scope, !function.interfaces.isSubset(of: reach) {
        return .failure(.unsupported("the node does not reach the function's data interface"))
      }
    }

    let log = context.log()
    let deadlines = UsbSerialDeadlineMux(environment: environment)
    var cores: [UInt8: UsbSerialCore] = [:]
    var granted = false
    // Every error from here on closes what was opened and releases the
    // environment's memory once.
    func closeDown() {
      for core in cores.values { _ = core.close(to: .stopped) }
      if granted { environment.released() }
    }
    for function in functions {
      let memory: UsbSerialSessionMemory
      switch environment.sessionMemory(regionBytes: configuration.regionBytes) {
      case .failure(let error):
        closeDown()
        return .failure(error)
      case .success(let grantedMemory): memory = grantedMemory
      }
      granted = true
      let core: UsbSerialCore
      switch openPort(
        function, memory: memory, usb: usb,
        environment: UsbSerialCoreEnvironment(
          core: function.controlInterface, shared: environment, deadlines: deadlines),
        log: log)
      {
      case .failure(let error):
        closeDown()
        return .failure(error)
      case .success(let opened): core = opened
      }
      cores[function.controlInterface] = core
    }

    // Bring-up: every step continues from a completion of the one before.
    // The ports come up together; a chip whose every port does not answer
    // inside the budget is given up as one device.
    for core in cores.values { core.turn { $0.start() } }
    var slices = 0
    var turns = 0
    while cores.values.contains(where: { $0.phase() == .starting }),
      slices < Self.bringUpSlices, turns < Self.bringUpTurns
    {
      if environment.awaitSession(milliseconds: Self.bringUpSliceMilliseconds) {
        turns += 1
      } else {
        slices += 1
      }
      for core in cores.values where core.phase() == .starting {
        core.turn { $0.service() }
      }
    }
    func bringUpError() -> DriverError? {
      for core in cores.values {
        switch core.phase() {
        case .running: continue
        case .removed: return .deviceRemoved
        case .failed: return core.state.withLock { $0.failure } ?? .deviceNotResponding
        default: return .deviceNotResponding
        }
      }
      return nil
    }
    if let error = bringUpError() {
      closeDown()
      return .failure(error)
    }

    // The ports' endpoints: on the node itself when it is one port, on a
    // published child of the device's per port of a multi-port chip.
    var children: [NodeHandle] = []
    if multiport {
      for number in cores.keys.sorted() {
        guard let core = cores[number],
          let registration = core.state.withLock({ $0.driver.registration })
        else {
          closeDown()
          for child in children { context.unpublish(child: child) }
          return .failure(.deviceNotResponding)
        }
        let published = context.publish(
          child: NodeDescriptionInput(
            name: "serial",
            busLocalAddress: [number],
            properties: [
              "usb.vendor": .u64(UInt64(usb.device.descriptor.vendor)),
              "usb.product": .u64(UInt64(usb.device.descriptor.product)),
              "usb.interfaceNumber": .u64(UInt64(number)),
            ]))
        let child: NodeHandle
        switch published {
        case .failure(let error):
          closeDown()
          for orphan in children { context.unpublish(child: orphan) }
          return .failure(error)
        case .success(let handle): child = handle
        }
        children.append(child)
        let endpoint = UsbSerialPortEndpoint(
          core: core,
          description: SerialPortDescription(
            sendsBreak: registration.sendsBreak, reportsSignals: registration.reportsSignals))
        if case .failure(let error) = context.register(
          node: child, implementation: endpoint, as: SerialFamily.self)
        {
          closeDown()
          for orphan in children { context.unpublish(child: orphan) }
          return .failure(error)
        }
      }
      // The device may have gone while its ports' nodes were published.
      if let error = bringUpError() {
        closeDown()
        for orphan in children { context.unpublish(child: orphan) }
        return .failure(error)
      }
    } else {
      guard let core = cores.values.first,
        let registration = core.state.withLock({ $0.driver.registration })
      else {
        closeDown()
        return .failure(.deviceNotResponding)
      }
      let endpoint = UsbSerialPortEndpoint(
        core: core,
        description: SerialPortDescription(
          sendsBreak: registration.sendsBreak, reportsSignals: registration.reportsSignals))
      if case .failure(let error) = context.register(
        node: own, implementation: endpoint, as: SerialFamily.self)
      {
        closeDown()
        return .failure(error)
      }
    }
    if usb.device.configuration.remoteWakeup {
      context.setProperty(key: "power.wakeCapable", value: .bool(true))
    }
    running.withLock {
      $0 = Running(cores: cores, children: children, deadlines: deadlines, context: context)
    }
    log.write(
      level: .info, category: "lifecycle",
      message: "started: " + cores.values.sorted { $0.session < $1.session }.map { $0.summary() }
        .joined(separator: "; ") + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// The USB host put completions on a session's ring.
  public func sessionSignalled() {
    guard let state = running.withLock({ $0 }) else { return }
    for core in state.cores.values { core.turn { $0.service() } }
  }

  /// A wait a function returned through the environment has passed. The
  /// fire belongs to the core whose wait the environment held, and only
  /// that core is told: another port's wait never certifies toward this
  /// one's, so no hold ends early however the ports interleave.
  public func deadlinePassed() {
    guard let state = running.withLock({ $0 }) else { return }
    if let owner = state.deadlines.consumeFire(), let core = state.cores[owner] {
      core.turn { $0.deadlinePassed() }
    }
    state.deadlines.pump()
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    let taken = running.withLock { running in
      let state = running
      running = nil
      return state
    }
    guard let state = taken else { return .success(()) }
    var served = false
    for core in state.cores.values {
      if core.close(to: reason == .removed ? .removed : .stopped) { served = true }
    }
    for child in state.children { state.context.unpublish(child: child) }
    environment.released()
    if served { environment.portChanged() }
    return .success(())
  }

  /// Every suspended state is the same to the functions: their transfers
  /// come off the bus, so the USB core can suspend the device, and bytes
  /// the clients send meanwhile wait. A multi-port chip suspends as one
  /// device: every port has to be running, because a partial suspend would
  /// leave the device awake for a port the power manager believes asleep.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let state = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    for core in state.cores.values {
      switch core.phase() {
      case .removed: return .failure(.deviceRemoved)
      case .failed: return .failure(.deviceNotResponding)
      default: break
      }
    }
    guard state.cores.values.allSatisfy({ $0.phase() == .running }) else {
      return .failure(.invalidRequest("driver is not running"))
    }
    for core in state.cores.values {
      _ = core.move(from: .running, to: .suspended, { $0.suspend() })
    }
    return .success(())
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let state = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    for core in state.cores.values {
      switch core.phase() {
      case .removed: return .failure(.deviceRemoved)
      case .failed: return .failure(.deviceNotResponding)
      default: break
      }
    }
    guard state.cores.values.allSatisfy({ $0.phase() == .suspended }) else {
      return .failure(.invalidRequest("driver is not suspended"))
    }
    for core in state.cores.values {
      guard let phase = core.move(from: .suspended, to: .running, { $0.resume() }) else {
        return .failure(.invalidRequest("driver is not suspended"))
      }
      switch phase {
      case .removed: return .failure(.deviceRemoved)
      case .failed: return .failure(.deviceNotResponding)
      default: break
      }
    }
    return .success(())
  }

  /// Takes the functions' transfers off the bus; the ports answer
  /// `deviceRemoved` from here on.
  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let state = running.withLock({ $0 }) else { return .success(()) }
    for core in state.cores.values {
      switch core.phase() {
      case .running:
        _ = core.move(from: .running, to: .leaving, { $0.suspend() })
      case .suspended:
        _ = core.move(from: .suspended, to: .leaving, { _ in UsbSerialService() })
      default: break
      }
    }
    environment.portChanged()
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard let state = running.withLock({ $0 }) else { return "not started" }
    return state.cores.keys.sorted().map { number in
      "port \(number): " + (state.cores[number]?.summary() ?? "unknown")
    }.joined(separator: "\n")
  }
}
