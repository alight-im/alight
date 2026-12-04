// The real-time clock driver as DeviceKit runs it (DeviceKit.md sections 8.2
// and 9.1): one `Driver` for the three clocks of this package, the
// `RealTimeClock` family endpoint it registers for the time service, and the
// manifest entries that bind it to platform nodes.

import Synchronization
import TarwinDeviceKit

/// The I/O ports of a CMOS clock as its slot grants them. `centuryRegister`
/// is the FADT's century index, a fact of the platform rather than of the
/// device's own resources.
public struct ClockPortBlock: Sendable {
  public let ports: any PortIoBackend
  public let indexPort: UInt16
  public let dataPort: UInt16
  public let centuryRegister: UInt8?

  public init(
    ports: any PortIoBackend, indexPort: UInt16, dataPort: UInt16, centuryRegister: UInt8?
  ) {
    self.ports = ports
    self.indexPort = indexPort
    self.dataPort = dataPort
    self.centuryRegister = centuryRegister
  }
}

/// What a clock device's `DeviceSlot` gives its driver (Tarwin.md section
/// 19.2). The driver process's runtime implements this over the slot's
/// kernel calls; the driver reaches no hardware any other way.
public protocol ClockSlot: Sendable {
  /// The first register range of the slot, mapped as device memory.
  func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError>
  /// The slot's port block, for a clock behind I/O ports.
  func ports(_ slot: DeviceSlotHandle) -> Result<ClockPortBlock, DriverError>
  /// The slot's wired interrupt, unbound; nil when the device has none.
  func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError>
  /// The control methods of the slot's device, for a clock firmware keeps.
  func firmware(_ slot: DeviceSlotHandle) -> Result<any ClockFirmware, DriverError>
}

extension ClockSlot {
  /// A runtime for machines whose clocks are all hardware grants no
  /// firmware.
  public func firmware(_ slot: DeviceSlotHandle) -> Result<any ClockFirmware, DriverError> {
    .failure(.unsupported("slot grants no firmware methods"))
  }
}

/// The clock hardware this package drives, as a node's properties name it.
public enum ClockKind: String, Equatable, Sendable, CaseIterable {
  case pl031
  case goldfish
  case cmos
  case timeAlarm

  /// The node's kind, from `dt.compatible` (most specific identity first) or
  /// `acpi.hid` and `acpi.cid`. A node naming none of them is not a clock of
  /// this driver.
  public init?(properties: [String: PropertyValue]) {
    func strings(_ key: String) -> [String] {
      switch properties[key] {
      case .string(let one): return [one]
      case .array(let many):
        return many.compactMap { if case .string(let text) = $0 { text } else { nil } }
      default: return []
      }
    }
    for identity in strings("dt.compatible") {
      if identity == PL031Clock.deviceTreeCompatible { self = .pl031; return }
      if identity == GoldfishClock.deviceTreeCompatible { self = .goldfish; return }
    }
    for identity in strings("acpi.hid") + strings("acpi.cid") {
      if identity == MC146818Clock.acpiHardwareID { self = .cmos; return }
      if identity == ACPITimeAlarmClock.acpiHardwareID { self = .timeAlarm; return }
    }
    return nil
  }
}

/// The `RealTimeClock` family endpoint: what the time service holds. Every
/// operation is serialized with the driver's interrupt handling. While the
/// driver is suspended, stopped or preparing for removal the operations are
/// refused; the device itself keeps time and keeps an armed alarm.
public final class RealTimeClockEndpoint: Sendable {
  enum Phase: Equatable, Sendable {
    case running
    case suspended
    case leaving
    case stopped
    case removed
  }
  struct State: Sendable {
    var clock: any RealTimeClock
    var phase = Phase.running
    var alarms: UInt64 = 0
    var handler: (@Sendable () -> Void)?
  }
  let state: Mutex<State>
  /// Whether the device can raise its alarm at all.
  public let alarmCapable: Bool
  public let limits: RealTimeClockLimits

  init(clock: any RealTimeClock, alarmCapable: Bool) {
    limits = clock.limits
    self.alarmCapable = alarmCapable
    state = Mutex(State(clock: clock))
  }

  private func running<T>(
    _ body: (inout any RealTimeClock) -> Result<T, DriverError>
  ) -> Result<T, DriverError> {
    state.withLock { state in
      switch state.phase {
      case .running: return body(&state.clock)
      case .suspended: return .failure(.invalidRequest("clock driver is suspended"))
      case .leaving, .stopped: return .failure(.invalidRequest("clock driver is stopped"))
      case .removed: return .failure(.deviceRemoved)
      }
    }
  }

  public func now() -> Result<WallClockTime, DriverError> { running { $0.now() } }
  public func set(_ time: WallClockTime) -> Result<Void, DriverError> { running { $0.set(time) } }

  /// Arms the one wake alarm. Refused on a device without an interrupt: an
  /// alarm nobody can be told about is not a wake source.
  public func setAlarm(atSeconds seconds: Int64) -> Result<Void, DriverError> {
    guard alarmCapable else { return .failure(.unsupported("clock has no alarm interrupt")) }
    return running { $0.setAlarm(atSeconds: seconds) }
  }
  public func cancelAlarm() -> Result<Void, DriverError> { running { $0.cancelAlarm() } }

  /// How many alarms have fired since the endpoint was registered. A client
  /// compares it with the count it last saw, so an alarm that fired while the
  /// system slept is never missed.
  public var alarmsFired: UInt64 { state.withLock { $0.alarms } }

  /// Called once per fired alarm, on the driver's interrupt thread, outside
  /// the endpoint's lock.
  public func setAlarmHandler(_ handler: (@Sendable () -> Void)?) {
    state.withLock { $0.handler = handler }
  }

  /// Acknowledges the device; returns the handler to call when the alarm was
  /// the cause.
  func serviceInterrupt() -> Result<(@Sendable () -> Void)?, DriverError> {
    state.withLock { state -> Result<(@Sendable () -> Void)?, DriverError> in
      guard state.phase != .removed else { return .failure(.deviceRemoved) }
      switch state.clock.serviceInterrupt() {
      case .failure(let error): return .failure(error)
      case .success(false): return .success(nil)
      case .success(true):
        state.alarms &+= 1
        return .success(state.handler ?? {})
      }
    }
  }

  func move(to phase: Phase, cancellingAlarm: Bool) -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase != .removed else { return .failure(.deviceRemoved) }
      if cancellingAlarm, case .failure(let error) = state.clock.cancelAlarm() {
        return .failure(error)
      }
      state.phase = phase
      if phase == .stopped || phase == .removed { state.handler = nil }
      return .success(())
    }
  }
  var phase: Phase { state.withLock { $0.phase } }
}

public enum RealTimeClockFamily: DeviceKitFamilyType {
  public static let familyName = "RealTimeClock"
  public typealias Implementation = RealTimeClockEndpoint
  public typealias Client = RealTimeClockEndpoint
}

/// The driver of one clock node. The process's port loop calls
/// `interruptDelivered()` when the key this driver bound its interrupt with
/// arrives.
public final class RealTimeClockDeviceDriver: Driver {
  private struct Running: Sendable {
    let kind: ClockKind
    let endpoint: RealTimeClockEndpoint
    let interrupt: InterruptSource?
    let log: any DriverLog
  }
  private let slot: any ClockSlot
  private let port: UInt64
  private let key: UInt64
  private let running = Mutex<Running?>(nil)

  /// `port` is the driver process's completion port and `key` the key its
  /// loop will see for this clock's interrupt.
  public init(slot: any ClockSlot, port: UInt64, key: UInt64) {
    self.slot = slot
    self.port = port
    self.key = key
  }

  /// The manifest entries of this package's one driver (DeviceKit.md A.1).
  /// The clock has no idle state of its own, so it asks for no runtime
  /// suspension; its alarm is its wake event.
  public static let manifestEntry = DriverManifestEntry(
    name: "RealTimeClock", executable: "RealTimeClockDriver.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [("dt.compatible", .scalar(.string(PL031Clock.deviceTreeCompatible)))], score: 500)!,
      MatchDictionary(
        forms: [("dt.compatible", .scalar(.string(GoldfishClock.deviceTreeCompatible)))],
        score: 500)!,
      MatchDictionary(
        forms: [("acpi.hid", .scalar(.string(MC146818Clock.acpiHardwareID)))], score: 500)!,
      MatchDictionary(
        forms: [("acpi.cid", .scalar(.string(MC146818Clock.acpiHardwareID)))], score: 400)!,
      MatchDictionary(
        forms: [("acpi.hid", .scalar(.string(ACPITimeAlarmClock.acpiHardwareID)))], score: 500)!,
      MatchDictionary(
        forms: [("acpi.cid", .scalar(.string(ACPITimeAlarmClock.acpiHardwareID)))], score: 400)!,
    ],
    familiesOffered: [RealTimeClockFamily.familyName], familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["alarm"]))

  public func probe(node: NodeInfo) async -> ProbeResult {
    guard ClockKind(properties: node.properties) != nil else {
      return .decline("node names no clock this driver knows")
    }
    return .accept(0)
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let kind = ClockKind(properties: node.properties) else {
      return .failure(.unsupported("node names no clock this driver knows"))
    }
    guard let handle = context.slot(), let nodeHandle = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("clock node has no device slot"))
    }
    // Constructing a clock identifies it where the hardware can be
    // identified and disarms whatever an earlier instance left armed: the
    // time service arms again when it reconnects (DeviceKit.md 8.5 rule 3).
    let clock: (any RealTimeClock)?
    // A clock firmware keeps has no interrupt: its alarm is a notification.
    var notifiedAlarm = false
    var timeAlarmCapabilities: UInt64?
    switch kind {
    case .pl031, .goldfish:
      switch slot.registers(handle) {
      case .failure(let error): return .failure(error)
      case .success(let backend):
        clock = kind == .pl031 ? PL031Clock(backend: backend) : GoldfishClock(backend: backend)
      }
    case .cmos:
      switch slot.ports(handle) {
      case .failure(let error): return .failure(error)
      case .success(let block):
        clock = MC146818Clock(
          ports: block.ports, indexPort: block.indexPort, dataPort: block.dataPort,
          centuryRegister: block.centuryRegister)
      }
    case .timeAlarm:
      switch slot.firmware(handle) {
      case .failure(let error): return .failure(error)
      case .success(let firmware):
        do throws(DriverError) {
          let made = try ACPITimeAlarmClock(firmware: firmware)
          notifiedAlarm = made.hasAlarm
          timeAlarmCapabilities = UInt64(
            made.capabilities.intersection(.defined).rawValue)
          clock = made
        } catch { return .failure(error) }
      }
    }
    guard let clock else { return .failure(.deviceNotResponding) }

    let interrupt: InterruptSource?
    if kind == .timeAlarm {
      interrupt = nil
    } else {
      switch slot.interrupt(handle) {
      case .failure(let error): return .failure(error)
      case .success(let source): interrupt = source
      }
    }
    let alarmCapable = interrupt != nil || notifiedAlarm
    let endpoint = RealTimeClockEndpoint(clock: clock, alarmCapable: alarmCapable)
    // The endpoint exists before the interrupt can be delivered, and the
    // driver is published as running before the family is, so neither an
    // early interrupt nor an early client finds half a driver.
    let log = context.log()
    running.withLock {
      $0 = Running(kind: kind, endpoint: endpoint, interrupt: interrupt, log: log)
    }
    if let interrupt, case .failure(let error) = interrupt.bind(port: port, key: key) {
      running.withLock { $0 = nil }
      return .failure(error)
    }
    context.setProperty(key: "power.wakeCapable", value: .bool(alarmCapable))
    if let timeAlarmCapabilities {
      // The power service needs the timer's exact reach before it chooses
      // an alarm for a sleep state. `_GCP` is ACPI evidence, so it stays
      // under `acpi.*`; reserved bits are not facts and are not carried.
      context.setProperty(key: "acpi.timeAlarmCapabilities", value: .u64(timeAlarmCapabilities))
    }
    switch context.register(node: nodeHandle, implementation: endpoint, as: RealTimeClockFamily.self)
    {
    case .failure(let error):
      running.withLock { $0 = nil }
      _ = endpoint.move(to: .stopped, cancellingAlarm: false)
      return .failure(error)
    case .success:
      log.write(
        level: .info, category: "lifecycle",
        message: "started \(kind.rawValue) clock"
          + (restart.map { ", restart \($0.count)" } ?? ""))
      return .success(())
    }
  }

  /// One delivery of the clock's interrupt: acknowledge the device, tell the
  /// time service when the alarm fired, and only then let the kernel unmask.
  public func interruptDelivered() {
    guard let current = running.withLock({ $0 }), let interrupt = current.interrupt,
      interrupt.noteDelivery() == .pending
    else { return }
    switch current.endpoint.serviceInterrupt() {
    case .success(let handler): handler?()
    case .failure(let error):
      current.log.write(
        level: .error, category: "interrupt", message: "clock did not acknowledge: \(error)")
    }
    if case .failure(let error) = interrupt.complete() {
      current.log.write(
        level: .error, category: "interrupt", message: "interrupt not completed: \(error)")
    }
  }

  /// What firmware notified the clock's device of (`Notify (device, value)`),
  /// carried here by whoever runs the platform's event methods. Only the
  /// Time and Alarm device's wake notification means anything: its timers
  /// are asked whether they expired, and the time service is told.
  public func firmwareNotified(_ value: UInt64) {
    guard let current = running.withLock({ $0 }), current.kind == .timeAlarm,
      value == ACPITimeAlarmClock.wakeNotification
    else { return }
    serviceFirmwareAlarm(current)
  }

  private func serviceFirmwareAlarm(_ current: Running) {
    switch current.endpoint.serviceInterrupt() {
    case .success(let handler): handler?()
    case .failure(.deviceRemoved): break
    case .failure(let error):
      current.log.write(
        level: .error, category: "interrupt", message: "wake timers not read: \(error)")
    }
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else { return .success(()) }
    let result: Result<Void, DriverError>
    switch reason {
    case .removed:
      // The device is gone; nothing is written to it.
      result = current.endpoint.move(to: .removed, cancellingAlarm: false)
    case .unbind:
      // Nobody will be listening for the alarm.
      result = current.endpoint.move(to: .stopped, cancellingAlarm: true)
    case .update, .shutdown, .restartRequested:
      // The alarm stays: across shutdown it is what powers the machine on,
      // and a replacement instance takes the device over.
      result = current.endpoint.move(to: .stopped, cancellingAlarm: false)
    }
    running.withLock { $0 = nil }
    if case .failure(.deviceRemoved) = result { return .success(()) }
    return result
  }

  /// The clock sits in the always-on domain and has no power state to enter:
  /// suspending closes the endpoint and leaves the alarm armed as the wake
  /// source it is (DeviceKit.md 16.3).
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard current.endpoint.phase == .running else {
      return .failure(.invalidRequest("driver is not running"))
    }
    return current.endpoint.move(to: .suspended, cancellingAlarm: false)
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard current.endpoint.phase == .suspended else {
      return .failure(.invalidRequest("driver is not suspended"))
    }
    let result = current.endpoint.move(to: .running, cancellingAlarm: false)
    // A timer that woke the machine has expired whether or not firmware's
    // notification survived the sleep: ask, so the alarm is never missed.
    if case .success = result, current.kind == .timeAlarm, current.endpoint.alarmCapable {
      serviceFirmwareAlarm(current)
    }
    return result
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.endpoint.move(to: .leaving, cancellingAlarm: true)
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let current = running.withLock({ $0 }) else { return "" }
    return
      "clock \(current.kind.rawValue) phase \(current.endpoint.phase) "
      + "alarmCapable \(current.endpoint.alarmCapable) alarmsFired \(current.endpoint.alarmsFired)"
  }
}
