// The xHCI controller as a DeviceKit driver (DeviceKit.md sections 8.2 and
// 10.2): one driver for the controller's node. It publishes a node for
// each device and each interface on the bus, offers `UsbDevice` on them
// to class drivers in other processes, and binds HID interfaces itself to
// the `Input` family, or to the `Sensors` family when the interface is a
// sensor hub.

import HIDInput
import HIDSensors
import Synchronization
import TarwinDeviceKit
import UsbDeviceRing
import UsbHID
import UsbHost

/// What the driver's process gives the driver: the resources of its slot
/// (Tarwin.md section 19.2), time, and the ways to wake its peers. The
/// driver runtime implements it; nothing here reaches hardware by itself.
public protocol UsbHostEnvironment: Sendable {
  func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError>
  /// Memory the controller can reach, confined to the slot's IOMMU domain.
  func memory(_ slot: DeviceSlotHandle) -> Result<any UsbDmaMemory, DriverError>
  func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource, DriverError>
  func delay() -> any UsbDelay
  /// Nanoseconds on the system monotonic clock, read in the interrupt path.
  /// Input and sensor ring records are stamped with this clock; a USB frame
  /// number is bus time and is never written to those rings unchanged.
  func monotonicNanoseconds() -> UInt64
  /// The producer side of a new ring to the input service for one HID
  /// interface of `device`.
  func inputStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
    -> InputReportWriter
  /// The input service sleeps on that ring: wake it.
  func signalInput(slot: UInt8, interface: UInt8)
  /// The producer side of a new ring to the sensor service for one HID
  /// interface of `device` that is a sensor hub.
  func sensorStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
    -> SensorSampleWriter
  /// The sensor service sleeps on that ring: wake it.
  func signalSensors(slot: UInt8, interface: UInt8)
  /// The class driver of `session` sleeps on its completion ring: wake it.
  func signalClient(session: UInt16)
}

/// The driver's state. The controller and everything built on it are
/// single-threaded objects; every use of them happens while `lock` is held,
/// which is what makes the class safe to share.
final class UsbHostCore: @unchecked Sendable {
  enum Phase { case running, suspended, leaving, stopped, removed }

  final class HID {
    var driver: UsbHIDDriver
    let slot: UInt8
    let interface: UInt8
    init(driver: consuming UsbHIDDriver, slot: UInt8, interface: UInt8) {
      self.driver = driver
      self.slot = slot
      self.interface = interface
    }
  }
  final class SensorHub {
    var driver: UsbHIDSensorDriver
    let slot: UInt8
    let interface: UInt8
    init(driver: consuming UsbHIDSensorDriver, slot: UInt8, interface: UInt8) {
      self.driver = driver
      self.slot = slot
      self.interface = interface
    }
  }
  struct Attached {
    let info: UsbDeviceInfo
    /// Tells this device from an earlier one that had the same slot.
    let generation: UInt64
    var nodes: [NodeHandle] = []
    /// Tags of the HID interfaces bound here, input devices and sensor
    /// hubs alike.
    var hids: [UInt64] = []
  }
  struct Open {
    let session: UsbDeviceRingSession
    let owner: ObjectIdentifier
  }
  /// What to tell the peers once the lock is released.
  struct Signals {
    var input: [(slot: UInt8, interface: UInt8)] = []
    var sensors: [(slot: UInt8, interface: UInt8)] = []
    var clients: [UInt16] = []
  }

  let environment: any UsbHostEnvironment
  let context: DriverContext
  let log: any DriverLog
  private let lock = Mutex(())
  private let controller: XHCIController
  private let host: UsbDeviceRingHost
  private var phase = Phase.running
  private var devices: [UInt8: Attached] = [:]
  private var hids: [UInt64: HID] = [:]
  private var sensorHubs: [UInt64: SensorHub] = [:]
  private var sessions: [UInt16: Open] = [:]
  private var generations: UInt64 = 0
  private var wake = UsbWakePolicy(remoteWakeup: true, connection: true)
  /// An interrupt was taken while suspended; it is completed once resumed.
  private var owed = false
  private var reports: UInt64 = 0

  init(environment: any UsbHostEnvironment, context: DriverContext, controller: XHCIController) {
    self.environment = environment
    self.context = context
    self.controller = controller
    log = context.log()
    host = UsbDeviceRingHost(controller: controller)
  }

  private func send(_ signals: Signals) {
    for (slot, interface) in signals.input {
      environment.signalInput(slot: slot, interface: interface)
    }
    for (slot, interface) in signals.sensors {
      environment.signalSensors(slot: slot, interface: interface)
    }
    for session in signals.clients { environment.signalClient(session: session) }
  }

  private static func tag(slot: UInt8, interface: UInt8) -> UInt64 {
    UInt64(slot) << 8 | UInt64(interface)
  }

  // MARK: Bus

  /// Presents one enumerated device: its node, a node per interface, and
  /// the families on them. Nodes are published under the controller, the
  /// only parent a driver can publish under; an interface is told from the
  /// device, and from the interfaces of other devices, by its address.
  private func attach(_ info: UsbDeviceInfo) {
    generations += 1
    var attached = Attached(info: info, generation: generations)
    defer { devices[info.slot] = attached }
    let deviceNode: NodeHandle
    switch context.publish(child: info.node) {
    case .failure(let error):
      log.write(
        level: .error, category: "bus", message: "device at \(info.portPath.bytes) not published: \(error)")
      return
    case .success(let handle): deviceNode = handle
    }
    attached.nodes.append(deviceNode)
    guard !info.isHub else { return }
    for description in info.interfaces {
      guard let number = description.busLocalAddress.first else { continue }
      var properties = description.properties
      var hid: HID?
      var sensorHub: SensorHub?
      if let interface = UsbHIDInterface(
        configuration: info.configuration, bytes: info.configurationBytes, number: number)
      {
        do throws(DriverError) {
          let tag = Self.tag(slot: info.slot, interface: number)
          // What the interface is, is in its report descriptor: a hub of
          // sensors goes to the sensor service, anything else to the input
          // service.
          var transport = UsbHIDTransport(controller: controller, device: info, interface: interface)
          let bytes = try HIDInputDevice<UsbHIDTransport>.readDescriptor(&transport)
          if let parsed = try? HIDReportDescriptor(bytes: bytes),
            HIDSensorLayout.describesSensors(parsed)
          {
            let driver = try UsbHIDSensorDriver(
              controller: controller, device: info, interface: interface, reportDescriptor: bytes,
              writer: try environment.sensorStream(device: info, interface: number), tag: tag)
            for (key, value) in driver.hub.nodeProperties { properties[key] = value }
            sensorHub = SensorHub(driver: driver, slot: info.slot, interface: number)
          } else {
            let driver = try UsbHIDDriver(
              controller: controller, device: info, interface: interface, reportDescriptor: bytes,
              writer: try environment.inputStream(device: info, interface: number), tag: tag)
            for (key, value) in driver.device.nodeProperties { properties[key] = value }
            hid = HID(driver: driver, slot: info.slot, interface: number)
          }
        } catch {
          // The interface stays visible for another driver to try.
          log.write(
            level: .error, category: "bus",
            message: "HID interface \(number) at \(info.portPath.bytes) not bound: \(error)")
        }
      }
      let node: NodeHandle
      switch context.publish(
        child: NodeDescriptionInput(
          name: description.name, busLocalAddress: info.portPath.bytes + [0, number],
          serial: info.node.serial, properties: properties))
      {
      case .failure(let error):
        log.write(
          level: .error, category: "bus", message: "interface \(number) not published: \(error)")
        if let endpoint = hid?.driver.endpoint ?? sensorHub?.driver.endpoint {
          _ = controller.cancel(slot: info.slot, endpoint: endpoint)
        }
        continue
      case .success(let handle): node = handle
      }
      attached.nodes.append(node)
      let registered: Result<FamilyEndpoint, DriverError>
      if let hid {
        hids[hid.driver.tag] = hid
        attached.hids.append(hid.driver.tag)
        registered = context.register(
          node: node,
          implementation: UsbInputEndpoint(
            core: self, slot: info.slot, interface: number, generation: attached.generation,
            reportDescriptor: hid.driver.device.descriptorBytes),
          as: InputFamily.self)
      } else if let sensorHub {
        sensorHubs[sensorHub.driver.tag] = sensorHub
        attached.hids.append(sensorHub.driver.tag)
        registered = context.register(
          node: node,
          implementation: UsbSensorsEndpoint(
            core: self, slot: info.slot, interface: number, generation: attached.generation,
            sensors: sensorHub.driver.hub.sensors),
          as: SensorsFamily.self)
      } else {
        registered = context.register(
          node: node,
          implementation: UsbDeviceLink(
            core: self, device: info,
            // The driver of a function's first interface reaches the rest
            // of the function through the same session.
            scope: .interfaces(
              usbFunctionInterfaces(
                configurationBytes: info.configurationBytes, interface: number)),
            generation: attached.generation),
          as: UsbDeviceFamily.self)
      }
      if case .failure(let error) = registered {
        log.write(
          level: .error, category: "bus", message: "interface \(number) offers nothing: \(error)")
      }
    }
    // A driver for the whole device would fight the interfaces bound here.
    guard attached.hids.isEmpty else { return }
    if case .failure(let error) = context.register(
      node: deviceNode,
      implementation: UsbDeviceLink(
        core: self, device: info, scope: .device, generation: attached.generation),
      as: UsbDeviceFamily.self)
    {
      log.write(level: .error, category: "bus", message: "device offers nothing: \(error)")
    }
  }

  /// Forgets a device the bus reported gone (or replaced).
  private func detach(_ slot: UInt8) {
    guard let attached = devices.removeValue(forKey: slot) else { return }
    for session in host.sessions(slot: slot) {
      sessions[session.id] = nil
      host.close(session)
    }
    for tag in attached.hids {
      hids[tag] = nil
      sensorHubs[tag] = nil
    }
    for node in attached.nodes.reversed() { context.unpublish(child: node) }
  }

  private func handle(_ events: [UsbBusEvent], _ signals: inout Signals) -> Set<UInt8> {
    var woken: Set<UInt8> = []
    for event in events {
      switch event {
      case .attached(let info):
        detach(info.slot)
        attach(info)
        woken.insert(info.slot)
      case .detached(let slot): detach(slot)
      case .wokeUp(let slot):
        woken.insert(slot)
        host.wokeUp(slot: slot)
        resubmit(slot)
      case .refused(let path, let error):
        log.write(level: .error, category: "bus", message: "device at \(path) refused: \(error)")
      }
    }
    return woken
  }

  /// Asks the HID interfaces of a device that runs again for reports again.
  private func resubmit(_ slot: UInt8) {
    for tag in devices[slot]?.hids ?? [] {
      if case .failure(let error)? = hids[tag]?.driver.resumed() ?? sensorHubs[tag]?.driver.resumed()
      {
        log.write(level: .error, category: "bus", message: "slot \(slot) not listening: \(error)")
      }
    }
  }

  /// Brings the bus up to date and moves what completed to its owners. A
  /// session may ask for bus work while it is pumped (a device reset),
  /// which no interrupt announces: that is done before returning. Each
  /// such round ends the sessions that asked, so the rounds end.
  private func turn(_ signals: inout Signals) {
    var rounds = 0
    repeat {
      rounds += 1
      guard serviceOnce(&signals) else { return }
    } while controller.busWorkWaiting && rounds < 256
  }

  /// False when the controller could not be serviced.
  private func serviceOnce(_ signals: inout Signals) -> Bool {
    // Stamp the interrupt before bus work: enumeration or recovery inside
    // service can take milliseconds, and input must not look that much
    // younger than the interrupt that carried it.
    let observed = environment.monotonicNanoseconds()
    let serviced: (events: [UsbBusEvent], completions: [UsbCompletion])
    switch controller.service() {
    case .failure(let error):
      log.write(level: .error, category: "interrupt", message: "controller not serviced: \(error)")
      return false
    case .success(let result): serviced = result
    }
    _ = handle(serviced.events, &signals)
    for completion in host.deliver(serviced.completions) {
      let outcome: Result<Bool, DriverError>
      let slot: UInt8
      let interface: UInt8
      if let hid = hids[completion.tag] {
        (slot, interface) = (hid.slot, hid.interface)
        outcome = hid.driver.completed(completion, timestampNanoseconds: observed)
        if case .success(true) = outcome { signals.input.append((slot, interface)) }
      } else if let hub = sensorHubs[completion.tag] {
        (slot, interface) = (hub.slot, hub.interface)
        outcome = hub.driver.completed(completion, timestampNanoseconds: observed)
        if case .success(true) = outcome { signals.sensors.append((slot, interface)) }
      } else {
        continue
      }
      switch outcome {
      case .success: if completion.status == .completed { reports += 1 }
      case .failure(.deviceRemoved): break  // its `detached` event follows
      case .failure(let error):
        log.write(
          level: .error, category: "interrupt",
          message: "slot \(slot) interface \(interface) stopped reporting: \(error)")
      }
    }
    publish(&signals)
    return true
  }

  /// Pumps the sessions that have news for their clients.
  private func publish(_ signals: inout Signals) {
    for (id, pump) in host.pumpTouched() {
      if pump.notifyClient { signals.clients.append(id) }
      if pump.failed {
        log.write(level: .error, category: "ring", message: "session \(id) broke its ring")
      }
    }
  }

  /// First look at the bus after bring-up.
  func begin() {
    let signals = lock.withLock { _ in
      var signals = Signals()
      turn(&signals)
      return signals
    }
    send(signals)
  }

  /// One interrupt. Returns whether it is to be completed now.
  func service() -> Bool {
    let (complete, signals) = lock.withLock { _ -> (Bool, Signals) in
      var signals = Signals()
      switch phase {
      case .running:
        turn(&signals)
        return (true, signals)
      case .suspended:
        // This is the wake. Events are read after `resume` has restored
        // the controller, and the line stays masked until then.
        owed = true
        return (false, signals)
      case .leaving, .stopped, .removed: return (true, signals)
      }
    }
    send(signals)
    return complete
  }

  // MARK: Power and lifecycle

  func suspend() -> Result<Void, DriverError> {
    lock.withLock { _ in
      guard phase == .running else { return .failure(.invalidRequest("driver is not running")) }
      // Sensors go to their sleeping states while their hubs can still be
      // told: the ones asked to wake the system keep reporting, the others
      // are switched off. A hub that does not take it is suspended with
      // the bus all the same.
      for hub in sensorHubs.values where !hub.driver.hub.suspended {
        if case .failure(let error) = hub.driver.hub.suspend() {
          log.write(
            level: .error, category: "power",
            message: "sensors of slot \(hub.slot) not put to sleep: \(error)")
        }
      }
      let result = controller.suspendController(wake: wake)
      switch result {
      case .success: phase = .suspended
      case .failure: wakeSensors()
      }
      return result
    }
  }

  /// Puts the requests of every sensor back in force after a sleep. A hub
  /// that was replaced while the system slept is a new hub and has none.
  private func wakeSensors() {
    for hub in sensorHubs.values where hub.driver.hub.suspended {
      switch hub.driver.hub.resume() {
      case .success, .failure(.deviceRemoved): break  // its `detached` event follows
      case .failure(let error):
        log.write(
          level: .error, category: "power",
          message: "sensors of slot \(hub.slot) not restored: \(error)")
      }
    }
  }

  /// Returns whether an interrupt taken while suspended is owed.
  func resume() -> Result<Bool, DriverError> {
    let outcome = lock.withLock { _ -> Result<(Bool, Signals), DriverError> in
      guard phase == .suspended else {
        return .failure(.invalidRequest("driver is not suspended"))
      }
      let events: [UsbBusEvent]
      switch controller.resumeController() {
      case .failure(let error): return .failure(error)
      case .success(let reported): events = reported
      }
      phase = .running
      var signals = Signals()
      let woken = handle(events, &signals)
      // Suspending cancelled what was waiting on every device that slept.
      for slot in devices.keys where !woken.contains(slot) {
        if controller.isSuspended(slot: slot) == false { resubmit(slot) }
      }
      wakeSensors()
      turn(&signals)
      let was = owed
      owed = false
      return .success((was, signals))
    }
    switch outcome {
    case .failure(let error): return .failure(error)
    case .success(let (owed, signals)):
      send(signals)
      return .success(owed)
    }
  }

  /// Closes the service. `halt` stops the controller, so it raises no
  /// interrupt nobody handles and masters no memory; a removed controller
  /// is not touched.
  func close(to next: Phase, halt: Bool, unpublish: Bool) -> Result<Void, DriverError> {
    lock.withLock { _ in
      let was = phase
      phase = next
      let live = halt && (was == .running || was == .suspended)
      // Sensors left reporting would keep sampling for nobody.
      if live && was == .running {
        for hub in sensorHubs.values { _ = hub.driver.hub.quiesce() }
      }
      for slot in Array(devices.keys) {
        // Nothing can be cancelled on a controller that is gone or stopped.
        for session in host.sessions(slot: slot) {
          sessions[session.id] = nil
          if live && was == .running { host.close(session) }
        }
        if unpublish { forget(slot) }
      }
      guard live else { return .success(()) }
      return controller.halt()
    }
  }

  /// Drops a device without a word to the bus.
  private func forget(_ slot: UInt8) {
    guard let attached = devices.removeValue(forKey: slot) else { return }
    for tag in attached.hids {
      hids[tag] = nil
      sensorHubs[tag] = nil
    }
    for node in attached.nodes.reversed() { context.unpublish(child: node) }
  }

  func setWake(_ policy: UsbWakePolicy) { lock.withLock { _ in wake = policy } }

  func summary() -> String {
    lock.withLock { _ in
      "phase \(phase) devices \(devices.count) hid \(hids.count)"
        + " sensor hubs \(sensorHubs.count) sessions \(sessions.count)"
        + " reports \(reports)"
    }
  }

  // MARK: Endpoints

  private func refusal() -> DriverError? {
    switch phase {
    case .running: nil
    case .removed: .deviceRemoved
    case .suspended, .leaving, .stopped: .invalidRequest("host controller is not running")
    }
  }

  func report(
    slot: UInt8, interface: UInt8, generation: UInt64, kind: HIDReportKind, reportID: UInt8,
    sending bytes: [UInt8]?
  ) -> Result<[UInt8], DriverError> {
    lock.withLock { _ in
      if let error = refusal() { return .failure(error) }
      guard devices[slot]?.generation == generation,
        let hid = hids[Self.tag(slot: slot, interface: interface)]
      else { return .failure(.deviceRemoved) }
      if let bytes { return hid.driver.device.send(bytes, kind: kind).map { [] } }
      return hid.driver.device.read(kind, reportID: reportID)
    }
  }

  func sensor(
    slot: UInt8, interface: UInt8, generation: UInt64, index: Int, request: SensorRequest?
  ) -> Result<SensorSetting, DriverError> {
    lock.withLock { _ in
      if let error = refusal() { return .failure(error) }
      guard devices[slot]?.generation == generation,
        let hub = sensorHubs[Self.tag(slot: slot, interface: interface)]
      else { return .failure(.deviceRemoved) }
      guard let request else { return hub.driver.hub.setting(sensor: index) }
      guard controller.isSuspended(slot: slot) != true else {
        return .failure(.invalidRequest("the device is suspended"))
      }
      return hub.driver.hub.configure(sensor: index, request)
    }
  }

  func open(
    _ link: UsbDeviceLink, ring: UsbRingMapping, region: UsbTransferRegion
  ) -> Result<UInt16, DriverError> {
    lock.withLock { _ in
      if let error = refusal() { return .failure(error) }
      guard let attached = devices[link.device.slot], attached.generation == link.generation
      else { return .failure(.deviceRemoved) }
      return host.open(device: attached.info, scope: link.scope, ring: ring.words, region: region)
        .map { session in
          sessions[session.id] = Open(session: session, owner: ObjectIdentifier(link))
          return session.id
        }
    }
  }

  func requestsWaiting(_ link: UsbDeviceLink, session id: UInt16) -> Result<Void, DriverError> {
    let outcome = lock.withLock { _ -> Result<Signals, DriverError> in
      if let error = refusal() { return .failure(error) }
      guard let open = sessions[id], open.owner == ObjectIdentifier(link) else {
        return .failure(
          devices[link.device.slot]?.generation == link.generation
            ? .invalidRequest("no such session") : .deviceRemoved)
      }
      var signals = Signals()
      let pump = host.pump(open.session)
      if pump.notifyClient { signals.clients.append(id) }
      // A synchronous request finished inside the pump may have news for
      // other sessions of the device.
      publish(&signals)
      // A reset the session asked for is done now; it ends the session.
      if controller.busWorkWaiting { turn(&signals) }
      guard !pump.failed else {
        sessions[id] = nil
        host.close(open.session)
        return .failure(.invalidRequest("the session's ring is corrupt"))
      }
      return .success(signals)
    }
    switch outcome {
    case .failure(let error): return .failure(error)
    case .success(let signals):
      send(signals)
      return .success(())
    }
  }

  func close(_ link: UsbDeviceLink, session id: UInt16) {
    lock.withLock { _ in
      guard let open = sessions[id], open.owner == ObjectIdentifier(link) else { return }
      sessions[id] = nil
      if phase == .running { host.close(open.session) }
    }
  }

  func list() -> Result<[UsbDeviceInfo], DriverError> {
    lock.withLock { _ in
      if phase == .removed { return .failure(.deviceRemoved) }
      return .success(devices.values.map(\.info))
    }
  }

  func suspend(slot: UInt8, remoteWakeup: Bool) -> Result<Bool, DriverError> {
    lock.withLock { _ in
      if let error = refusal() { return .failure(error) }
      guard devices[slot] != nil else { return .failure(.deviceRemoved) }
      return controller.suspend(slot: slot, remoteWakeup: remoteWakeup)
    }
  }

  func resume(slot: UInt8) -> Result<Void, DriverError> {
    let outcome = lock.withLock { _ -> Result<Signals, DriverError> in
      if let error = refusal() { return .failure(error) }
      guard devices[slot] != nil else { return .failure(.deviceRemoved) }
      guard controller.isSuspended(slot: slot) == true else { return .success(Signals()) }
      if case .failure(let error) = controller.resume(slot: slot) { return .failure(error) }
      host.wokeUp(slot: slot)
      resubmit(slot)
      var signals = Signals()
      publish(&signals)
      return .success(signals)
    }
    switch outcome {
    case .failure(let error): return .failure(error)
    case .success(let signals):
      send(signals)
      return .success(())
    }
  }
}

/// The `UsbDevice` endpoint of one device node or interface node. It
/// answers for the device it was made for only: once that device is
/// unplugged it reports `deviceRemoved`, whatever takes its place.
public final class UsbDeviceLink: UsbDeviceEndpoint {
  private let core: UsbHostCore
  public let device: UsbDeviceInfo
  public let scope: UsbRingScope
  let generation: UInt64

  init(core: UsbHostCore, device: UsbDeviceInfo, scope: UsbRingScope, generation: UInt64) {
    self.core = core
    self.device = device
    self.scope = scope
    self.generation = generation
  }

  public func open(ring: UsbRingMapping, region: UsbTransferRegion) -> Result<UInt16, DriverError> {
    core.open(self, ring: ring, region: region)
  }
  public func requestsWaiting(session: UInt16) -> Result<Void, DriverError> {
    core.requestsWaiting(self, session: session)
  }
  public func close(session: UInt16) { core.close(self, session: session) }
}

/// The `Input` endpoint of one HID interface.
public final class UsbInputEndpoint: InputDeviceEndpoint {
  private let core: UsbHostCore
  private let generation: UInt64
  public let slot: UInt8
  public let interface: UInt8
  public let reportDescriptor: [UInt8]

  init(
    core: UsbHostCore, slot: UInt8, interface: UInt8, generation: UInt64, reportDescriptor: [UInt8]
  ) {
    self.core = core
    self.slot = slot
    self.interface = interface
    self.generation = generation
    self.reportDescriptor = reportDescriptor
  }

  public func send(_ bytes: [UInt8], kind: HIDReportKind) -> Result<Void, DriverError> {
    core.report(
      slot: slot, interface: interface, generation: generation, kind: kind, reportID: 0,
      sending: bytes
    ).map { _ in }
  }
  public func read(_ kind: HIDReportKind, reportID: UInt8) -> Result<[UInt8], DriverError> {
    core.report(
      slot: slot, interface: interface, generation: generation, kind: kind, reportID: reportID,
      sending: nil)
  }
}

/// The `Sensors` endpoint of one HID interface that is a sensor hub.
public final class UsbSensorsEndpoint: SensorHubEndpoint {
  private let core: UsbHostCore
  private let generation: UInt64
  public let slot: UInt8
  public let interface: UInt8
  public let sensors: [SensorInfo]

  init(core: UsbHostCore, slot: UInt8, interface: UInt8, generation: UInt64, sensors: [SensorInfo]) {
    self.core = core
    self.slot = slot
    self.interface = interface
    self.generation = generation
    self.sensors = sensors
  }

  public func configure(sensor: Int, _ request: SensorRequest) -> Result<SensorSetting, DriverError>
  {
    core.sensor(
      slot: slot, interface: interface, generation: generation, index: sensor, request: request)
  }
  public func setting(sensor: Int) -> Result<SensorSetting, DriverError> {
    core.sensor(slot: slot, interface: interface, generation: generation, index: sensor, request: nil)
  }
}

final class UsbHostLink: UsbHostEndpoint {
  private let core: UsbHostCore
  init(core: UsbHostCore) { self.core = core }
  func devices() -> Result<[UsbDeviceInfo], DriverError> { core.list() }
  func suspend(slot: UInt8, remoteWakeup: Bool) -> Result<Bool, DriverError> {
    core.suspend(slot: slot, remoteWakeup: remoteWakeup)
  }
  func resume(slot: UInt8) -> Result<Void, DriverError> { core.resume(slot: slot) }
}

/// The driver of an xHCI controller's node. The process's port loop calls
/// `interruptDelivered()` when the key bound for the interrupt arrives.
public final class XHCIHostDriver: Driver {
  private struct Running: Sendable {
    let core: UsbHostCore
    let interrupt: InterruptSource
  }
  private let environment: any UsbHostEnvironment
  private let port: UInt64
  private let key: UInt64
  private let running = Mutex<Running?>(nil)

  /// `port` is the driver process's completion port and `key` the key its
  /// loop will see for the controller's interrupt.
  public init(environment: any UsbHostEnvironment, port: UInt64, key: UInt64) {
    self.environment = environment
    self.port = port
    self.key = key
  }

  /// The PCI class code of an xHCI controller: serial bus, USB, xHCI.
  static let classCode: UInt64 = 0x0c_03_30
  static let compatible = ["generic-xhci", "snps,dwc3"]
  static let hardwareIDs = ["PNP0D10"]

  /// The driver's entry for its package manifest (DeviceKit.md A.1): any
  /// xHCI controller, however firmware describes it. A device plugged in
  /// or asking for attention can wake the system.
  public static let manifestEntry = DriverManifestEntry(
    name: "XHCIHost", executable: "UsbHostDriver.Main",
    matchDictionaries: [
      MatchDictionary(forms: [("pci.class", .scalar(.u64(classCode)))], score: 300)!,
      MatchDictionary(
        forms: [("dt.compatible", .anyOf(compatible.map { .string($0) }))], score: 300)!,
      MatchDictionary(forms: [("acpi.hid", .anyOf(hardwareIDs.map { .string($0) }))], score: 300)!,
      MatchDictionary(forms: [("acpi.cid", .anyOf(hardwareIDs.map { .string($0) }))], score: 200)!,
    ],
    familiesOffered: [
      UsbHostFamily.familyName, UsbDeviceFamily.familyName, InputFamily.familyName,
      SensorsFamily.familyName,
    ], familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["usb"]))

  private static func names(_ properties: [String: PropertyValue]) -> Bool {
    if properties["pci.class"] == .u64(classCode) { return true }
    func any(_ key: String, of names: [String]) -> Bool {
      switch properties[key] {
      case .string(let name)?: return names.contains(name)
      case .array(let values)?:
        for case .string(let name) in values where names.contains(name) { return true }
        return false
      default: return false
      }
    }
    return any("dt.compatible", of: compatible) || any("acpi.hid", of: hardwareIDs)
      || any("acpi.cid", of: hardwareIDs)
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.names(node.properties) ? .accept(0) : .decline("node is not an xHCI controller")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard Self.names(node.properties) else {
      return .failure(.unsupported("node is not an xHCI controller"))
    }
    guard let slot = context.slot() else {
      return .failure(.invalidRequest("controller node has no device slot"))
    }
    let core: UsbHostCore
    let interrupt: InterruptSource
    do throws(DriverError) {
      let registers = try environment.registers(slot).get()
      let memory = try environment.memory(slot).get()
      interrupt = try environment.interrupt(slot).get()
      // Bringing the controller up resets it: whatever firmware or an
      // earlier instance left running is gone.
      core = UsbHostCore(
        environment: environment, context: context,
        controller: try XHCIController(
          registers: registers, memory: memory, delay: environment.delay()))
    } catch { return .failure(error) }
    running.withLock { $0 = Running(core: core, interrupt: interrupt) }
    if case .failure(let error) = interrupt.bind(port: port, key: key) {
      running.withLock { $0 = nil }
      _ = core.close(to: .stopped, halt: true, unpublish: false)
      return .failure(error)
    }
    context.setProperty(key: "power.wakeCapable", value: .bool(true))
    if let handle = NodeHandle(rawValue: node.id),
      case .failure(let error) = context.register(
        node: handle, implementation: UsbHostLink(core: core), as: UsbHostFamily.self)
    {
      core.log.write(level: .error, category: "lifecycle", message: "no UsbHost: \(error)")
    }
    core.begin()
    core.log.write(
      level: .info, category: "lifecycle",
      message: "started: " + core.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// One delivery of the controller's interrupt: the bus is brought up to
  /// date, completions go to their owners, then the kernel unmasks.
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

  /// What the power service armed for the next sleep (DeviceKit.md 16.4).
  /// Remote wakeup and connection changes are armed until it says otherwise.
  public func armWake(_ policy: UsbWakePolicy) {
    running.withLock { $0 }?.core.setWake(policy)
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else { return .success(()) }
    running.withLock { $0 = nil }
    let result =
      reason == .removed
      ? current.core.close(to: .removed, halt: false, unpublish: true)
      : current.core.close(to: .stopped, halt: true, unpublish: true)
    if case .failure(.deviceRemoved) = result { return .success(()) }
    return result
  }

  /// Every device is suspended, the armed wake sources are left on, and
  /// the controller saves its state and stops (xHCI 1.2 section 4.23.2).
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
      if owed { complete(current) }
      return .success(())
    }
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.core.close(to: .leaving, halt: true, unpublish: false)
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let current = running.withLock({ $0 }) else { return "" }
    return current.core.summary()
  }
}
