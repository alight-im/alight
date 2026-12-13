// SCMI as DeviceKit runs it (DeviceKit.md sections 8.2 and 14.3): the
// `Driver` of the firmware interface's node, and the `Clock`, `Regulator`,
// `Reset`, `PowerDomain`, `PinControl` and `Performance` families it
// registers there, one for each protocol the platform implements.

import PlatformServices
import Synchronization
import TarwinDeviceKit

/// What the driver's process gives the driver. The driver runtime
/// implements it.
public protocol SCMIEnvironment: Sendable {
  /// The channel's shared memory area (the node's `shmem`), mapped.
  func sharedMemory(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError>
  /// What tells the platform a command is waiting: the node's mailbox, or
  /// its call into firmware.
  func doorbell(_ slot: DeviceSlotHandle) -> Result<any SCMIDoorbell, DriverError>
  /// The platform's completion interrupt, unbound; nil when it has none.
  func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError>
  /// The longest firmware says the platform takes to answer, when it says.
  func responseMicroseconds(_ slot: DeviceSlotHandle) -> UInt32?
  /// The pin-control states firmware describes below the interface, with
  /// their pins, groups and function named as the platform names those
  /// resources. This is asked for only when the platform implements the
  /// pin-control protocol.
  func pinControlDescription(
    _ slot: DeviceSlotHandle
  ) -> Result<SCMIPinControlDescription, DriverError>
  /// Waits on the driver's port for the interrupt's key, or until
  /// `microseconds` pass.
  func awaitInterrupt(microseconds: UInt32) -> Bool
  /// The agent-directed shared memory area when the firmware interface has
  /// one (a second entry of the node's `shmem`), mapped. Nil means the
  /// interface is synchronous-only.
  func eventSharedMemory(_ slot: DeviceSlotHandle)
    -> Result<(any MmioRegisterBackend)?, DriverError>
  /// Memory the platform describes as one fastchannel, mapped into this
  /// driver process. `address` and `byteCount` are exactly the wire
  /// description; nil means this composition has no fastchannel mapping and
  /// operations keep their ordinary command form. The environment remains
  /// responsible for accepting only memory that belongs to the interface.
  func fastChannelMemory(
    _ slot: DeviceSlotHandle, address: UInt64, byteCount: UInt64
  ) -> Result<(any MmioRegisterBackend)?, DriverError>
  /// The interrupt of the agent-directed event lane, unbound. It is
  /// distinct evidence from the command completion interrupt: without it a
  /// delayed response cannot be distinguished from the platform still
  /// writing the event area.
  func eventInterrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError>
  /// Waits on the driver's port for the event interrupt's key, or until
  /// `microseconds` pass.
  func awaitEventInterrupt(microseconds: UInt32) -> Bool
  func pause(microseconds: UInt32)
  func monotonicNanoseconds() -> UInt64
}

extension SCMIEnvironment {
  /// Synchronous-only environments predating an agent-directed lane.
  public func eventSharedMemory(_ slot: DeviceSlotHandle)
    -> Result<(any MmioRegisterBackend)?, DriverError>
  { .success(nil) }
  public func fastChannelMemory(
    _ slot: DeviceSlotHandle, address: UInt64, byteCount: UInt64
  ) -> Result<(any MmioRegisterBackend)?, DriverError> {
    .success(nil)
  }
  public func eventInterrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError> {
    .success(nil)
  }
  public func awaitEventInterrupt(microseconds: UInt32) -> Bool {
    // Source compatibility for synchronous-only environments. Waiting on
    // the command interrupt here would consume the wrong key, so an
    // environment that supplies an event lane must implement the distinct
    // wait rather than inherit one.
    pause(microseconds: microseconds)
    return false
  }
}

/// The platform, shared by the families. Commands are serialized; one that
/// arrives while the driver is suspended is refused, and after the driver
/// stopped the platform is gone.
final class SCMIAgent: Sendable {
  enum Phase: Sendable { case running, suspended, leaving, stopped, removed }

  struct State: Sendable {
    var platform: SCMIPlatform
    var phase = Phase.running
  }
  private let state: Mutex<State>
  let identity: SCMIIdentity

  init(platform: SCMIPlatform) {
    identity = platform.identity
    state = Mutex(State(platform: platform))
  }

  func running<Value: Sendable>(
    _ body: (inout SCMIPlatform) throws(DriverError) -> Value
  ) -> Result<Value, DriverError> {
    state.withLock { state in
      switch state.phase {
      case .running: break
      case .suspended: return .failure(.invalidRequest("the platform interface is suspended"))
      case .leaving, .stopped, .removed: return .failure(.deviceRemoved)
      }
      do throws(DriverError) {
        return .success(try body(&state.platform))
      } catch {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
    }
  }

  var phase: Phase { state.withLock { $0.phase } }
  var counters: SCMICounters { state.withLock { $0.platform.channel.counters } }

  /// Drains one platform-initiated event after the event interrupt. Unlike
  /// a command this is admitted while suspended: subscriptions stay
  /// platform state across the suspended epoch, and draining the lane keeps
  /// wake evidence ordered until the families can be used again.
  func serviceEvents() -> Result<Bool, DriverError> {
    state.withLock { state in
      switch state.phase {
      case .running, .suspended: break
      case .leaving, .stopped, .removed: return .failure(.deviceRemoved)
      }
      do throws(DriverError) {
        return .success(try state.platform.serviceEvents())
      } catch {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
    }
  }

  func move(to phase: Phase, from allowed: [Phase]) -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase != .removed else { return .failure(.deviceRemoved) }
      guard allowed.contains(state.phase) else {
        return .failure(.invalidRequest("the platform interface is not in a state to do that"))
      }
      state.phase = phase
      return .success(())
    }
  }

  func summary() -> String {
    state.withLock { state in
      let platform = state.platform
      let counters = platform.channel.counters
      func count(_ family: SCMIPlatform.Family?) -> String { family.map { "\($0.count)" } ?? "no" }
      return "\(state.phase), vendor \(identity.vendor)"
        + (identity.subVendor.isEmpty ? "" : "/\(identity.subVendor)")
        + ", implementation \(identity.implementationVersion)"
        + ", base \(platform.baseVersion >> 16).\(platform.baseVersion & 0xffff)"
        + ", \(count(platform.clocks)) clocks, \(count(platform.regulators)) regulators"
        + ", \(count(platform.resets)) resets, \(count(platform.domains)) power domains"
        + (platform.pinControl.map {
          ", \($0.pinCount) pins in \($0.groupCount) groups"
        } ?? ", no pin control")
        + (platform.performance.map { ", \($0.count) performance domains" } ?? "")
        + (platform.sensors.map { ", \($0.count) sensors" } ?? "")
        + (platform.powercap.map { ", \($0.count) powercap domains" } ?? "")
        + (platform.systemPower == nil ? "" : ", system power")
        + (platform.unusable.isEmpty ? "" : ", unusable protocols \(platform.unusable)")
        + ", commands \(counters.commands), refusals \(counters.refusals)"
        + ", busy retries \(counters.busyRetries), timeouts \(counters.timeouts)"
        + ", malformed answers \(counters.malformedAnswers)"
    }
  }
}

/// The `Clock` family's implementation.
public struct SCMIClocks: ClockController {
  let agent: SCMIAgent
  public let clockCount: Int
  public func describe(clock: Int) -> Result<ClockDescription, DriverError> {
    agent.running { platform throws(DriverError) in try platform.describe(clock: clock) }
  }
  public func isEnabled(clock: Int) -> Result<Bool, DriverError> {
    agent.running { platform throws(DriverError) in try platform.isEnabled(clock: clock) }
  }
  public func setEnabled(clock: Int, _ enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setEnabled(clock: clock, enabled)
    }
  }
  public func rate(clock: Int) -> Result<UInt64, DriverError> {
    agent.running { platform throws(DriverError) in try platform.rate(clock: clock) }
  }
  public func setRate(
    clock: Int, hertz: UInt64, rounding: ClockRounding
  ) -> Result<UInt64, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setRate(clock: clock, hertz: hertz, rounding: rounding)
    }
  }
  public func parent(clock: Int) -> Result<Int, DriverError> {
    agent.running { platform throws(DriverError) in try platform.parent(clock: clock) }
  }
  public func setParent(clock: Int, parent: Int) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setParent(clock: clock, parent: parent)
    }
  }
  public func dutyCycle(clock: Int) -> Result<UInt32, DriverError> {
    agent.running { platform throws(DriverError) in try platform.dutyCycle(clock: clock) }
  }
  public func setDutyCycle(clock: Int, percent: UInt32) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setDutyCycle(clock: clock, percent: percent)
    }
  }
  /// Subscribes or unsubscribes this agent to completed rate transitions.
  public func setRateNotifications(clock: Int, enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setClockRateNotifications(clock: clock, enabled: enabled)
    }
  }
  /// Subscribes or unsubscribes this agent to rate changes requested by
  /// another agent or by the platform itself.
  public func setRateRequestNotifications(clock: Int, enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setClockRateRequestNotifications(clock: clock, enabled: enabled)
    }
  }
  public func takeEvents() -> Result<SCMIClockEventDrain, DriverError> {
    agent.running { platform throws(DriverError) in platform.takeClockEvents() }
  }
}

/// The `Regulator` family's implementation.
public struct SCMIRegulators: RegulatorController {
  let agent: SCMIAgent
  public let regulatorCount: Int
  public func describe(regulator: Int) -> Result<RegulatorDescription, DriverError> {
    agent.running { platform throws(DriverError) in try platform.describe(regulator: regulator) }
  }
  public func isEnabled(regulator: Int) -> Result<Bool, DriverError> {
    agent.running { platform throws(DriverError) in try platform.isEnabled(regulator: regulator) }
  }
  public func setEnabled(regulator: Int, _ enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setEnabled(regulator: regulator, enabled)
    }
  }
  public func voltage(regulator: Int) -> Result<Int64, DriverError> {
    agent.running { platform throws(DriverError) in try platform.voltage(regulator: regulator) }
  }
  public func setVoltage(regulator: Int, microvolts: Int64) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setVoltage(regulator: regulator, microvolts: microvolts)
    }
  }
}

/// The `Reset` family's implementation.
public struct SCMIResets: ResetController {
  let agent: SCMIAgent
  public let resetCount: Int
  public func describe(reset: Int) -> Result<ResetDescription, DriverError> {
    agent.running { platform throws(DriverError) in try platform.describe(reset: reset) }
  }
  public func setAsserted(reset: Int, _ asserted: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setAsserted(reset: reset, asserted)
    }
  }
  public func pulse(reset: Int) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in try platform.pulse(reset: reset) }
  }
  /// Subscribes or unsubscribes this agent to reset-issued notifications
  /// for the domain. Delivery is platform state; draining is local state.
  public func setNotifications(reset: Int, enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setResetNotifications(reset: reset, enabled: enabled)
    }
  }
  public func takeEvents() -> Result<SCMIResetEventDrain, DriverError> {
    agent.running { platform throws(DriverError) in platform.takeResetEvents() }
  }
}

/// The `PowerDomain` family's implementation.
public struct SCMIPowerDomains: PowerDomainController {
  let agent: SCMIAgent
  public let domainCount: Int
  public func describe(domain: Int) -> Result<PowerDomainDescription, DriverError> {
    agent.running { platform throws(DriverError) in try platform.describe(domain: domain) }
  }
  public func state(domain: Int) -> Result<PowerDomainState, DriverError> {
    agent.running { platform throws(DriverError) in try platform.state(domain: domain) }
  }
  public func setOn(domain: Int, _ on: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in try platform.setOn(domain: domain, on) }
  }
  /// Subscribes or unsubscribes this agent to completed transitions of
  /// the domain. Delivery is platform state; draining is local state.
  public func setStateNotifications(domain: Int, enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPowerDomainStateNotifications(domain: domain, enabled: enabled)
    }
  }
  /// Subscribes or unsubscribes this agent to other agents' requests for
  /// the domain, the shared-domain coordination evidence the protocol
  /// keeps distinct from completed transitions.
  public func setStateRequestNotifications(domain: Int, enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPowerDomainStateRequestNotifications(domain: domain, enabled: enabled)
    }
  }
  public func takeEvents() -> Result<SCMIPowerDomainEventDrain, DriverError> {
    agent.running { platform throws(DriverError) in platform.takePowerDomainEvents() }
  }
}

/// The `Performance` family's implementation.
public struct SCMIPerformance: PerformanceController {
  let agent: SCMIAgent
  public let domainCount: Int
  public let powerScale: PerformancePowerScale
  public func describe(domain: Int) -> Result<PerformanceDomainDescription, DriverError> {
    agent.running { platform throws(DriverError) in try platform.describePerformance(domain: domain) }
  }
  public func level(domain: Int) -> Result<UInt32, DriverError> {
    agent.running { platform throws(DriverError) in try platform.performanceLevel(domain: domain) }
  }
  public func setLevel(domain: Int, level: UInt32) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPerformanceLevel(domain: domain, level: level)
    }
  }
  public func limits(domain: Int) -> Result<PerformanceLimits, DriverError> {
    agent.running { platform throws(DriverError) in try platform.performanceLimits(domain: domain) }
  }
  public func setLimits(domain: Int, _ limits: PerformanceLimits) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPerformanceLimits(domain: domain, limits: limits)
    }
  }
  public func qosConfiguration(
    domain: Int, capability: PerformanceQoSCapability
  ) -> Result<UInt32, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.performanceQoSConfiguration(domain: domain, capability: capability)
    }
  }
  public func setQoSConfiguration(
    domain: Int, capability: PerformanceQoSCapability, value: UInt32
  ) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPerformanceQoSConfiguration(
        domain: domain, capability: capability, value: value)
    }
  }
  public func resetQoSConfiguration(
    domain: Int, capability: PerformanceQoSCapability, scope: PerformanceQoSResetScope
  ) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.resetPerformanceQoSConfiguration(
        domain: domain, capability: capability, scope: scope)
    }
  }
  public func reduceSustainedLevel(domain: Int, level: UInt32) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.reducePerformanceSustainedLevel(domain: domain, level: level)
    }
  }
  /// Subscribes or unsubscribes this agent to changes in the domain's
  /// allowed lower and upper levels.
  public func setLimitsNotifications(domain: Int, enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPerformanceLimitsNotifications(domain: domain, enabled: enabled)
    }
  }
  /// Subscribes or unsubscribes this agent to completed changes in the
  /// domain's performance level.
  public func setLevelNotifications(domain: Int, enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPerformanceLevelNotifications(domain: domain, enabled: enabled)
    }
  }
  public func takeEvents() -> Result<SCMIPerformanceEventDrain, DriverError> {
    agent.running { platform throws(DriverError) in platform.takePerformanceEvents() }
  }
}

/// The `PlatformSensor` family's implementation.
public struct SCMISensors: PlatformSensorController {
  let agent: SCMIAgent
  public let sensorCount: Int
  public func describe(sensor: Int) -> Result<PlatformSensorDescription, DriverError> {
    agent.running { platform throws(DriverError) in try platform.describe(sensor: sensor) }
  }
  public func configuration(sensor: Int) -> Result<PlatformSensorConfiguration, DriverError> {
    agent.running { platform throws(DriverError) in try platform.sensorConfiguration(sensor: sensor) }
  }
  public func setConfiguration(
    sensor: Int, _ configuration: PlatformSensorConfiguration
  ) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setSensorConfiguration(sensor: sensor, configuration: configuration)
    }
  }
  public func read(sensor: Int) -> Result<PlatformSensorReading, DriverError> {
    agent.running { platform throws(DriverError) in try platform.read(sensor: sensor) }
  }
  public func setTripPoint(
    sensor: Int, point: UInt8, value: Int64, direction: PlatformSensorTripDirection
  ) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setSensorTripPoint(
        sensor: sensor, point: point, value: value, direction: direction)
    }
  }
  public func setTripPointNotifications(sensor: Int, enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setSensorTripPointNotifications(sensor: sensor, enabled: enabled)
    }
  }
  public func setContinuousUpdateNotifications(sensor: Int, enabled: Bool)
    -> Result<Void, DriverError>
  {
    agent.running { platform throws(DriverError) in
      try platform.setSensorContinuousUpdateNotifications(sensor: sensor, enabled: enabled)
    }
  }
  public func takeEvents() -> Result<PlatformSensorEventDrain, DriverError> {
    agent.running { platform throws(DriverError) in platform.takeSensorEvents() }
  }
}

/// The system-power protocol's control surface. DeviceKit's power plane
/// has no family for whole-system transitions, so the driver does not
/// register this as a family: the composition that owns the driver uses
/// it for the platform power-off, restart and suspend primitive the power
/// service composes (Tarwin.md section 26.1). Every transition is final
/// by nature; the answer, when one comes at all, only means the platform
/// took the request.
public struct SCMISystemPower: Sendable {
  let agent: SCMIAgent
  /// The state the platform last put the system in or is putting it in.
  public func state() -> Result<SCMISystemPowerState, DriverError> {
    agent.running { platform throws(DriverError) in try platform.systemPowerState() }
  }
  /// Asks for a terminal transition. `graceful` gives the platform the
  /// time to wind down cleanly where it can.
  public func setState(
    _ state: SCMISystemPowerState, graceful: Bool = true
  ) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setSystemPowerState(state, graceful: graceful)
    }
  }
  /// Subscribes or unsubscribes this agent to system-power transition
  /// requests made by other agents or the platform. The subscription is a
  /// platform command; draining the events it produces is local state.
  public func setNotifications(enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setSystemPowerNotifications(enabled: enabled)
    }
  }
  public func takeEvents() -> Result<SCMISystemPowerEventDrain, DriverError> {
    agent.running { platform throws(DriverError) in platform.takeSystemPowerEvents() }
  }
}

/// The powercap protocol's control surface: the power ceilings of the
/// platform's powercap domains, in each domain's own published power
/// scale. DeviceKit's power plane has no powercap family yet, so this is
/// the composition's surface rather than a registered family.
public struct SCMIPowercaps: Sendable {
  let agent: SCMIAgent
  public let domainCount: Int
  public func describe(domain: Int) -> Result<PowercapDomainDescription, DriverError> {
    agent.running { platform throws(DriverError) in try platform.describePowercap(domain: domain) }
  }
  /// The ceiling one of the domain's power limits is kept inside now.
  /// Limit zero is the long-term limit; domains without concurrent power
  /// capping have only that one.
  public func cap(domain: Int, limit: Int = 0) -> Result<UInt32, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.powercapCap(domain: domain, limit: limit)
    }
  }
  /// Keeps the power limit inside `cap`; the limit has that ceiling when
  /// this returns, whether the platform performed the change before its
  /// answer or completed it with the asynchronous form's delayed response.
  public func setCap(domain: Int, limit: Int = 0, cap: UInt32) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPowercapCap(domain: domain, limit: limit, cap: cap)
    }
  }
  /// The interval the domain averages power measurements over, in
  /// microseconds.
  public func measurementAveragingInterval(domain: Int) -> Result<UInt32, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.powercapMeasurementAveragingInterval(domain: domain)
    }
  }
  public func setMeasurementAveragingInterval(
    domain: Int, microseconds: UInt32
  ) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPowercapMeasurementAveragingInterval(
        domain: domain, microseconds: microseconds)
    }
  }
  /// The interval one of the domain's power limits is enforced over, in
  /// microseconds. A version-2 platform has one power averaging interval,
  /// so this is the same value as the measurement interval there.
  public func cappingAveragingInterval(domain: Int, limit: Int = 0) -> Result<UInt32, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.powercapCappingAveragingInterval(domain: domain, limit: limit)
    }
  }
  public func setCappingAveragingInterval(
    domain: Int, limit: Int = 0, microseconds: UInt32
  ) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPowercapCappingAveragingInterval(
        domain: domain, limit: limit, microseconds: microseconds)
    }
  }
  public func measurements(domain: Int) -> Result<PowercapMeasurements, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.powercapMeasurements(domain: domain)
    }
  }
  /// Subscribes or unsubscribes this agent to cap and capping-interval
  /// change events of the whole domain. Protocol version 3 events name
  /// their CPL; version 2 events concern the domain's one limit and PAI.
  public func setCapNotifications(domain: Int, enabled: Bool) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPowercapCapNotifications(domain: domain, enabled: enabled)
    }
  }
  /// Subscribes or unsubscribes this agent to measurement events. The
  /// thresholds are exact values in the domain's power scale and replace
  /// the agent's prior thresholds on the wire, including when disabling.
  /// In protocol version 3 the same subscription also carries measurement
  /// averaging-interval changes when the domain advertises them.
  public func setMeasurementNotifications(
    domain: Int, enabled: Bool, lowerThreshold: UInt32, upperThreshold: UInt32
  ) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.setPowercapMeasurementNotifications(
        domain: domain, enabled: enabled, lowerThreshold: lowerThreshold,
        upperThreshold: upperThreshold)
    }
  }
  /// Drains powercap events already copied out of the platform's event
  /// lane. This is local driver state and costs no platform command.
  public func takeEvents() -> Result<PowercapEventDrain, DriverError> {
    agent.running { platform throws(DriverError) in platform.takePowercapEvents() }
  }
}

/// The driver of the firmware interface's node. The process's port loop
/// calls `interruptDelivered()` for a delivery no command was waiting for.
public final class SCMIDriver: Driver {
  private struct Running: Sendable {
    let agent: SCMIAgent
    let interrupt: InterruptSource?
    let eventInterrupt: InterruptSource?
    let log: any DriverLog
    let powercapDomainCount: Int?
    let hasSystemPower: Bool
  }
  private let environment: any SCMIEnvironment
  private let port: UInt64
  private let key: UInt64
  private let eventKey: UInt64?
  private let running = Mutex<Running?>(nil)

  /// Transport evidence counters for diagnostics and tests.
  public var counters: SCMICounters {
    running.withLock { current in current?.agent.counters } ?? SCMICounters()
  }

  /// The system-power control surface, once the driver is started on a
  /// platform that implements the protocol.
  public var systemPower: SCMISystemPower? {
    running.withLock { current in
      guard let current, current.hasSystemPower else { return nil }
      return SCMISystemPower(agent: current.agent)
    }
  }

  /// The powercap control surface, once the driver is started on a
  /// platform that implements the protocol.
  public var powercaps: SCMIPowercaps? {
    running.withLock { current in
      guard let current, let count = current.powercapDomainCount else { return nil }
      return SCMIPowercaps(agent: current.agent, domainCount: count)
    }
  }

  /// `port` is the driver process's completion port and `key` the key its
  /// loop will see for the platform's completion interrupt. When the node
  /// has an agent-directed event lane, `eventKey` is the distinct key its
  /// interrupt uses; without one the lane is not admitted and asynchronous
  /// command forms fall back to their synchronous forms.
  public init(
    environment: any SCMIEnvironment, port: UInt64, key: UInt64, eventKey: UInt64? = nil
  ) {
    self.environment = environment
    self.port = port
    self.key = key
    self.eventKey = eventKey
  }

  /// The device-tree bindings whose transport is a shared memory area: with
  /// a mailbox, and with a call into firmware.
  public static let deviceTreeCompatibles = ["arm,scmi", "arm,scmi-smc"]

  public static let manifestEntry = DriverManifestEntry(
    name: "SCMI", executable: "SCMI.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [("dt.compatible", .anyOf(deviceTreeCompatibles.map { .string($0) }))], score: 500)!
    ],
    familiesOffered: [
      ClockFamily.familyName, RegulatorFamily.familyName, ResetFamily.familyName,
      PowerDomainFamily.familyName, PinControlFamily.familyName, PerformanceFamily.familyName,
      PlatformSensorFamily.familyName,
    ], familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  static func matches(_ properties: [String: PropertyValue]) -> Bool {
    switch properties["dt.compatible"] {
    case .string(let name)?: return deviceTreeCompatibles.contains(name)
    case .array(let values)?:
      for case .string(let name) in values where deviceTreeCompatibles.contains(name) {
        return true
      }
      return false
    default: return false
    }
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.matches(node.properties) ? .accept(0) : .decline("node is not an SCMI interface")
  }

  /// A command's waits, with each delivery it consumes accounted for.
  private struct Waiter: SCMIWaiter {
    let environment: any SCMIEnvironment
    let interrupt: InterruptSource?
    var events = false
    func awaitInterrupt(microseconds: UInt32) -> Bool {
      guard let interrupt else {
        environment.pause(microseconds: microseconds)
        return false
      }
      let delivered =
        events
        ? environment.awaitEventInterrupt(microseconds: microseconds)
        : environment.awaitInterrupt(microseconds: microseconds)
      guard delivered else { return false }
      return interrupt.noteDelivery() == .pending
    }
    func interruptHandled() { _ = interrupt?.complete() }
    func pause(microseconds: UInt32) { environment.pause(microseconds: microseconds) }
    func nanoseconds() -> UInt64 { environment.monotonicNanoseconds() }
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard Self.matches(node.properties) else {
      return .failure(.unsupported("node is not an SCMI interface"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("interface node has no device slot"))
    }
    let memory: any MmioRegisterBackend
    switch environment.sharedMemory(slot) {
    case .failure(let error): return .failure(error)
    case .success(let mapped): memory = mapped
    }
    let doorbell: any SCMIDoorbell
    switch environment.doorbell(slot) {
    case .failure(let error): return .failure(error)
    case .success(let found): doorbell = found
    }
    let interrupt: InterruptSource?
    switch environment.interrupt(slot) {
    case .failure(let error): return .failure(error)
    case .success(let source): interrupt = source
    }
    // The platform only raises the interrupt for a command that asks for
    // it, so binding before the first command delivers nothing stale.
    if let interrupt, case .failure(let error) = interrupt.bind(port: port, key: key) {
      return .failure(error)
    }
    var configuration = SCMIChannelConfiguration(interruptDriven: interrupt != nil)
    if let microseconds = environment.responseMicroseconds(slot), microseconds > 0 {
      configuration.responseMicroseconds = microseconds
    }

    let eventMemory: (any MmioRegisterBackend)?
    switch environment.eventSharedMemory(slot) {
    case .failure(let error): return .failure(error)
    case .success(let mapped): eventMemory = mapped
    }
    let eventSource: InterruptSource?
    switch environment.eventInterrupt(slot) {
    case .failure(let error): return .failure(error)
    case .success(let source): eventSource = source
    }
    var eventChannel: SCMIEventChannel?
    if let eventMemory, let eventSource, let eventKey, eventKey != key {
      if case .failure(let error) = eventSource.bind(port: port, key: eventKey) {
        return .failure(error)
      }
      do throws(DriverError) {
        eventChannel = try SCMIEventChannel(
          memory: eventMemory,
          waiter: Waiter(environment: environment, interrupt: eventSource, events: true))
      } catch { return .failure(error) }
    }

    var platform: SCMIPlatform
    do throws(DriverError) {
      let fastChannelEnvironment = environment
      let fastChannelMapping = SCMIFastChannelMemoryMapping { address, byteCount in
        fastChannelEnvironment.fastChannelMemory(slot, address: address, byteCount: byteCount)
      }
      platform = try SCMIPlatform(
        channel: try SCMIChannel(
          memory: memory, doorbell: doorbell,
          waiter: Waiter(environment: environment, interrupt: interrupt),
          configuration: configuration), events: eventChannel,
        fastChannelMapping: fastChannelMapping)
    } catch { return .failure(error) }
    if platform.pinControl != nil {
      let pinDescription: SCMIPinControlDescription
      switch environment.pinControlDescription(slot) {
      case .failure(let error): return .failure(error)
      case .success(let description): pinDescription = description
      }
      do throws(DriverError) {
        try platform.installPinStates(pinDescription.states)
      } catch { return .failure(error) }
    }

    let agent = SCMIAgent(platform: platform)
    let log = context.log()
    running.withLock {
      $0 = Running(
        agent: agent, interrupt: interrupt, eventInterrupt: eventChannel == nil ? nil : eventSource,
        log: log, powercapDomainCount: platform.powercap?.count,
        hasSystemPower: platform.systemPower != nil)
    }
    func fail(_ error: DriverError) -> Result<Void, DriverError> {
      running.withLock { $0 = nil }
      _ = agent.move(to: .stopped, from: [.running])
      return .failure(error)
    }
    context.setProperty(key: "scmi.vendor", value: .string(platform.identity.vendor))
    context.setProperty(
      key: "scmi.protocols", value: .array(platform.identity.protocols.map { .u64(UInt64($0)) }))
    if let clocks = platform.clocks {
      context.setProperty(key: "clock.count", value: .u64(UInt64(clocks.count)))
      if case .failure(let error) = context.register(
        node: own, implementation: SCMIClocks(agent: agent, clockCount: clocks.count),
        as: ClockFamily.self)
      {
        return fail(error)
      }
    }
    if let regulators = platform.regulators {
      context.setProperty(key: "regulator.count", value: .u64(UInt64(regulators.count)))
      if case .failure(let error) = context.register(
        node: own,
        implementation: SCMIRegulators(agent: agent, regulatorCount: regulators.count),
        as: RegulatorFamily.self)
      {
        return fail(error)
      }
    }
    if let resets = platform.resets {
      context.setProperty(key: "reset.count", value: .u64(UInt64(resets.count)))
      if case .failure(let error) = context.register(
        node: own, implementation: SCMIResets(agent: agent, resetCount: resets.count),
        as: ResetFamily.self)
      {
        return fail(error)
      }
    }
    if let domains = platform.domains {
      context.setProperty(key: "power-domain.count", value: .u64(UInt64(domains.count)))
      if case .failure(let error) = context.register(
        node: own, implementation: SCMIPowerDomains(agent: agent, domainCount: domains.count),
        as: PowerDomainFamily.self)
      {
        return fail(error)
      }
    }
    if let performance = platform.performance {
      context.setProperty(
        key: "performance-domain.count", value: .u64(UInt64(performance.count)))
      if case .failure(let error) = context.register(
        node: own,
        implementation: SCMIPerformance(
          agent: agent, domainCount: performance.count, powerScale: performance.powerScale),
        as: PerformanceFamily.self)
      {
        return fail(error)
      }
    }
    if let powercap = platform.powercap {
      context.setProperty(key: "powercap-domain.count", value: .u64(UInt64(powercap.count)))
    }
    if platform.systemPower != nil {
      context.setProperty(key: "scmi.system-power", value: .u64(1))
    }
    if let sensors = platform.sensors {
      context.setProperty(key: "sensor.count", value: .u64(UInt64(sensors.count)))
      if case .failure(let error) = context.register(
        node: own,
        implementation: SCMISensors(agent: agent, sensorCount: sensors.count),
        as: PlatformSensorFamily.self)
      {
        return fail(error)
      }
    }
    if let pins = platform.pinControl {
      context.setProperty(key: "pinctrl.pins", value: .u64(UInt64(pins.pinCount)))
      context.setProperty(key: "pinctrl.states", value: .u64(UInt64(platform.pinStates.count)))
      if case .failure(let error) = context.register(
        node: own,
        implementation: SCMIPins(
          agent: agent, pinCount: pins.pinCount, stateCount: platform.pinStates.count),
        as: PinControlFamily.self)
      {
        return fail(error)
      }
    }
    log.write(
      level: .info, category: "lifecycle",
      message: "started: " + agent.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// A delivery of the agent-directed lane outside a command wait. The
  /// kernel is completed while the agent still owns the shared lane, the
  /// same ordering a command wait uses: the platform cannot publish the
  /// next event before the interrupt is unmasked, so one event cannot be
  /// coalesced away inside this service. Even malformed or unexpected
  /// evidence releases the lane so one platform fault cannot jam every
  /// later event.
  public func eventInterruptDelivered() {
    guard let current = running.withLock({ $0 }), let interrupt = current.eventInterrupt,
      interrupt.noteDelivery() == .pending
    else { return }
    if case .failure(let error) = interrupt.complete() {
      current.log.write(
        level: .error, category: "interrupt", message: "event interrupt not completed: \(error)")
    }
    if case .failure(let error) = current.agent.serviceEvents() {
      current.log.write(
        level: .error, category: "interrupt", message: "platform event not serviced: \(error)")
    }
  }

  /// A delivery outside any command: the answer of one the driver gave up
  /// on. There is nothing to read; the kernel unmasks.
  public func interruptDelivered() {
    guard let current = running.withLock({ $0 }), let interrupt = current.interrupt,
      interrupt.noteDelivery() == .pending
    else { return }
    if case .failure(let error) = interrupt.complete() {
      current.log.write(
        level: .error, category: "interrupt", message: "interrupt not completed: \(error)")
    }
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else { return .success(()) }
    running.withLock { $0 = nil }
    let all: [SCMIAgent.Phase] = [.running, .suspended, .leaving, .stopped]
    let result = current.agent.move(to: reason == .removed ? .removed : .stopped, from: all)
    if case .failure(.deviceRemoved) = result { return .success(()) }
    return result
  }

  /// The platform keeps what it was asked across every suspended state:
  /// suspending only stops commands.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    return current.agent.move(to: .suspended, from: [.running])
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.agent.move(to: .running, from: [.suspended])
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.agent.move(to: .leaving, from: [.running, .suspended])
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let current = running.withLock({ $0 }) else { return "" }
    return current.agent.summary()
  }
}
