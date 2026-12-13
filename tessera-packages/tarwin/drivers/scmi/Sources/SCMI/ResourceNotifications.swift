// Power-domain, performance, clock and reset notifications are
// platform-initiated evidence on the agent-directed lane. Their
// subscriptions are protocol commands; their queues are local
// back-pressure boundaries, independent so a storm in one resource family
// cannot discard another family's evidence.

import PlatformServices
import TarwinDeviceKit

/// One platform-initiated power-domain event. `stateChanged` is the
/// completed transition the platform selected, which can differ from what
/// any one agent requested; `stateChangeRequested` is another agent's
/// request before the platform's coordination decision.
public enum SCMIPowerDomainEvent: Equatable, Sendable {
  case stateChanged(domain: Int, agent: UInt32, state: PowerDomainState)
  case stateChangeRequested(domain: Int, agent: UInt32, requestedState: PowerDomainState)
}

/// Events removed from the power-domain controller's bounded queue.
public struct SCMIPowerDomainEventDrain: Equatable, Sendable {
  public let events: [SCMIPowerDomainEvent]
  public let dropped: UInt64
  public init(events: [SCMIPowerDomainEvent], dropped: UInt64) {
    self.events = events
    self.dropped = dropped
  }
}

/// One platform-initiated performance-domain event. Levels and limits are
/// translated back from the version-4 indexed wire when the domain uses
/// it; nil in limits is the protocol's no-limit value on that side.
public enum SCMIPerformanceEvent: Equatable, Sendable {
  case limitsChanged(domain: Int, agent: UInt32, limits: PerformanceLimits)
  case levelChanged(domain: Int, agent: UInt32, level: UInt32)
}

/// Events removed from the performance controller's bounded queue.
public struct SCMIPerformanceEventDrain: Equatable, Sendable {
  public let events: [SCMIPerformanceEvent]
  public let dropped: UInt64
  public init(events: [SCMIPerformanceEvent], dropped: UInt64) {
    self.events = events
    self.dropped = dropped
  }
}

/// One platform-initiated clock-rate event. `rateChanged` is a completed
/// transition; `rateChangeRequested` is coordination evidence about a
/// request another agent or the platform made, before any transition.
public enum SCMIClockEvent: Equatable, Sendable {
  case rateChanged(clock: Int, agent: UInt32, hertz: UInt64)
  case rateChangeRequested(clock: Int, agent: UInt32, requestedHertz: UInt64)
}

/// Events removed from the clock controller's bounded queue.
public struct SCMIClockEventDrain: Equatable, Sendable {
  public let events: [SCMIClockEvent]
  public let dropped: UInt64
  public init(events: [SCMIClockEvent], dropped: UInt64) {
    self.events = events
    self.dropped = dropped
  }
}

/// One reset state exactly as the reset protocol encodes it. The only
/// architectural state is cold reset; every implementation-defined state
/// is opaque evidence identified by the low 31 bits of its wire value.
public enum SCMIResetState: Equatable, Sendable {
  case cold
  case implementationDefined(identifier: UInt32)
}

/// One platform-initiated reset event: the causing agent, reset domain
/// and exact reset state issued on it.
public struct SCMIResetEvent: Equatable, Sendable {
  public let reset: Int
  public let agent: UInt32
  public let state: SCMIResetState
  public init(reset: Int, agent: UInt32, state: SCMIResetState) {
    self.reset = reset
    self.agent = agent
    self.state = state
  }
}

/// Events removed from the reset controller's bounded queue.
public struct SCMIResetEventDrain: Equatable, Sendable {
  public let events: [SCMIResetEvent]
  public let dropped: UInt64
  public init(events: [SCMIResetEvent], dropped: UInt64) {
    self.events = events
    self.dropped = dropped
  }
}

extension SCMIPlatform {
  /// Decode one device-power-domain state exactly as Table 6 encodes it:
  /// bit 30 is context loss, bits 27...0 are the implementation-defined
  /// state identifier, and the remaining high bits are reserved evidence.
  static func powerDomainState(wire state: UInt32) throws(DriverError) -> PowerDomainState {
    guard state & 0xb000_0000 == 0 else {
      throw .hardware(state, "the platform's power-domain state uses reserved bits")
    }
    switch state {
    case 0: return .on
    case Power.off: return .off
    default:
      return .other(identifier: state & Power.identifier, retains: state & Power.lost == 0)
    }
  }

  private mutating func notificationCommandImplemented(
    _ protocolID: UInt8, _ message: UInt8, allowedAttributes: UInt32 = 0, _ what: String
  ) throws(DriverError) -> Bool {
    guard let attributes = try channel.messageAttributes(protocolID, message, what)
    else { return false }
    guard attributes & ~allowedAttributes == 0 else {
      throw .hardware(attributes, "the platform's notification message attributes are reserved")
    }
    return true
  }

  private mutating func enqueuePowerDomainEvent(_ event: SCMIPowerDomainEvent) {
    if pendingPowerDomainEvents.count < Self.maximumPendingPowerDomainEvents {
      pendingPowerDomainEvents.append(event)
    } else {
      droppedPowerDomainEvents += 1
    }
  }

  private mutating func enqueuePerformanceEvent(_ event: SCMIPerformanceEvent) {
    if pendingPerformanceEvents.count < Self.maximumPendingPerformanceEvents {
      pendingPerformanceEvents.append(event)
    } else {
      droppedPerformanceEvents += 1
    }
  }

  /// Validates and queues one power-domain notification. Message zero is
  /// a completed state change and message one a request made by another
  /// agent; both have exactly agent, domain and state words.
  mutating func acceptPowerDomainNotification(_ event: SCMIEventMessage) throws(DriverError) -> Bool {
    guard event.type == SCMIEventMessage.notification,
      event.protocolID == SCMIProtocolID.powerDomain
    else { return false }
    guard event.message == 0 || event.message == 1 else { return false }
    guard event.values.count == 3 else {
      throw .hardware(
        UInt32(event.values.count), "the platform's power-domain notification is malformed")
    }
    let agent = event.values[0]
    guard let domains, event.values[1] < UInt32(domains.count) else { return false }
    let domain = Int(event.values[1])
    let state = try Self.powerDomainState(wire: event.values[2])
    switch event.message {
    case 0:
      guard stateNotificationPowerDomains.contains(domain) else { return false }
      enqueuePowerDomainEvent(.stateChanged(domain: domain, agent: agent, state: state))
    default:
      guard stateRequestNotificationPowerDomains.contains(domain) else { return false }
      enqueuePowerDomainEvent(
        .stateChangeRequested(domain: domain, agent: agent, requestedState: state))
    }
    return true
  }

  /// Subscribes or unsubscribes this agent to completed state transitions
  /// of one power domain. Discovery is deliberately conjunctive: the
  /// domain's attributes bit, the optional command's presence, and an
  /// event lane large enough for the fixed three-word event all have to
  /// exist before the platform is asked to enable delivery.
  mutating func setPowerDomainStateNotifications(domain: Int, enabled: Bool) throws(DriverError) {
    let id = try resource(domains, domain, "power domain")
    let wire = try powerDomainWireDescription(domain: domain)
    guard wire.stateChangeNotifications else {
      throw .unsupported("the power domain has no state-change notifications")
    }
    guard let eventChannel = events, eventChannel.capacity >= 3 else {
      throw .unsupported("the platform interface has no event lane for a power-domain notification")
    }
    guard try notificationCommandImplemented(
      SCMIProtocolID.powerDomain, Power.stateNotify,
      "subscribing to power-domain state notifications")
    else {
      throw .unsupported("the platform has no power-domain state-notification command")
    }
    _ = try channel.call(
      SCMIProtocolID.powerDomain, Power.stateNotify, [id, enabled ? 1 : 0],
      "subscribing to power-domain state notifications")
    if enabled {
      stateNotificationPowerDomains.insert(domain)
    } else {
      stateNotificationPowerDomains.remove(domain)
    }
  }

  /// Subscribes or unsubscribes this agent to requests other agents make
  /// for one shared power domain. These events are coordination evidence,
  /// not completed transitions.
  mutating func setPowerDomainStateRequestNotifications(
    domain: Int, enabled: Bool
  ) throws(DriverError) {
    let id = try resource(domains, domain, "power domain")
    let wire = try powerDomainWireDescription(domain: domain)
    guard wire.stateChangeRequestedNotifications else {
      throw .unsupported("the power domain has no state-request notifications")
    }
    guard let eventChannel = events, eventChannel.capacity >= 3 else {
      throw .unsupported("the platform interface has no event lane for a power-domain notification")
    }
    guard try notificationCommandImplemented(
      SCMIProtocolID.powerDomain, Power.stateChangeRequestedNotify,
      "subscribing to power-domain state-request notifications")
    else {
      throw .unsupported("the platform has no power-domain state-request-notification command")
    }
    _ = try channel.call(
      SCMIProtocolID.powerDomain, Power.stateChangeRequestedNotify, [id, enabled ? 1 : 0],
      "subscribing to power-domain state-request notifications")
    if enabled {
      stateRequestNotificationPowerDomains.insert(domain)
    } else {
      stateRequestNotificationPowerDomains.remove(domain)
    }
  }

  /// Removes all power-domain events already copied out of the event lane.
  /// This is local driver state, not a platform command.
  mutating func takePowerDomainEvents() -> SCMIPowerDomainEventDrain {
    let drain = SCMIPowerDomainEventDrain(
      events: pendingPowerDomainEvents, dropped: droppedPowerDomainEvents)
    pendingPowerDomainEvents.removeAll(keepingCapacity: false)
    droppedPowerDomainEvents = 0
    return drain
  }

  /// Validates and queues one performance notification. On the indexed
  /// version-4 wire the level words are table positions. Limits use the
  /// same effective-range canon as the read operation: zero or the table's
  /// own boundary is no effective limit on that side.
  mutating func acceptPerformanceNotification(_ event: SCMIEventMessage) throws(DriverError) -> Bool {
    guard event.type == SCMIEventMessage.notification,
      event.protocolID == SCMIProtocolID.performance
    else { return false }
    guard event.message == 0 || event.message == 1 else { return false }
    guard event.values.count >= 2 else {
      throw .hardware(
        UInt32(event.values.count), "the platform's performance notification is short")
    }
    let agent = event.values[0]
    guard let performance, event.values[1] < UInt32(performance.count) else { return false }
    let domain = Int(event.values[1])

    switch event.message {
    case 0:
      guard limitsNotificationPerformanceDomains.contains(domain) else { return false }
      guard let wire = performanceDescriptions[domain] else {
        throw .hardware(event.values[1], "the platform's performance notification is undescribed")
      }
      guard event.values.count == 4 else {
        throw .hardware(
          UInt32(event.values.count), "the platform's performance limits notification is malformed")
      }
      func limit(_ value: UInt32) throws(DriverError) -> UInt32? {
        guard value != 0 else { return nil }
        let level = try performanceLevel(wire: value, in: wire)
        guard wire.levels.contains(where: { $0.level == level }) else {
          throw .hardware(value, "the platform's performance limit names no level")
        }
        return level
      }
      var upper = try limit(event.values[2])
      var lower = try limit(event.values[3])
      if upper == wire.levels.last?.level { upper = nil }
      if lower == wire.levels.first?.level { lower = nil }
      if let upper, let lower, upper < lower {
        throw .hardware(event.values[2], "the platform's performance limits are inverted")
      }
      enqueuePerformanceEvent(
        .limitsChanged(
          domain: domain, agent: agent, limits: PerformanceLimits(lower: lower, upper: upper)))
      return true

    case 1:
      guard levelNotificationPerformanceDomains.contains(domain) else { return false }
      guard let wire = performanceDescriptions[domain] else {
        throw .hardware(event.values[1], "the platform's performance notification is undescribed")
      }
      guard event.values.count == 3 else {
        throw .hardware(
          UInt32(event.values.count), "the platform's performance level notification is malformed")
      }
      let level = try performanceLevel(wire: event.values[2], in: wire)
      guard wire.levels.contains(where: { $0.level == level }) else {
        throw .hardware(event.values[2], "the platform's performance level names no level")
      }
      enqueuePerformanceEvent(.levelChanged(domain: domain, agent: agent, level: level))
      return true

    default:
      return false
    }
  }

  /// Subscribes or unsubscribes this agent to one performance domain's
  /// limit changes. The immutable domain bit, optional command evidence
  /// and fixed four-word event-lane capacity are all required.
  mutating func setPerformanceLimitsNotifications(
    domain: Int, enabled: Bool
  ) throws(DriverError) {
    let id = try performanceResource(domain)
    let wire = try performanceWireDescription(domain)
    guard wire.limitsChangeNotifications else {
      throw .unsupported("the performance domain has no limits-change notifications")
    }
    guard let eventChannel = events, eventChannel.capacity >= 4 else {
      throw .unsupported("the platform interface has no event lane for a performance notification")
    }
    guard try notificationCommandImplemented(
      SCMIProtocolID.performance, Performance.limitsNotify, allowedAttributes: 1,
      "subscribing to performance limits notifications")
    else {
      throw .unsupported("the platform has no performance limits-notification command")
    }
    _ = try channel.call(
      SCMIProtocolID.performance, Performance.limitsNotify, [id, enabled ? 1 : 0],
      "subscribing to performance limits notifications")
    if enabled {
      limitsNotificationPerformanceDomains.insert(domain)
    } else {
      limitsNotificationPerformanceDomains.remove(domain)
    }
  }

  /// Subscribes or unsubscribes this agent to one performance domain's
  /// completed level changes, including changes caused by this agent's
  /// own commands as the protocol requires.
  mutating func setPerformanceLevelNotifications(
    domain: Int, enabled: Bool
  ) throws(DriverError) {
    let id = try performanceResource(domain)
    let wire = try performanceWireDescription(domain)
    guard wire.levelChangeNotifications else {
      throw .unsupported("the performance domain has no level-change notifications")
    }
    guard let eventChannel = events, eventChannel.capacity >= 3 else {
      throw .unsupported("the platform interface has no event lane for a performance notification")
    }
    guard try notificationCommandImplemented(
      SCMIProtocolID.performance, Performance.levelNotify, allowedAttributes: 1,
      "subscribing to performance level notifications")
    else {
      throw .unsupported("the platform has no performance level-notification command")
    }
    _ = try channel.call(
      SCMIProtocolID.performance, Performance.levelNotify, [id, enabled ? 1 : 0],
      "subscribing to performance level notifications")
    if enabled {
      levelNotificationPerformanceDomains.insert(domain)
    } else {
      levelNotificationPerformanceDomains.remove(domain)
    }
  }

  /// Removes all performance events already copied out of the event lane.
  /// This is local driver state, not a platform command.
  mutating func takePerformanceEvents() -> SCMIPerformanceEventDrain {
    let drain = SCMIPerformanceEventDrain(
      events: pendingPerformanceEvents, dropped: droppedPerformanceEvents)
    pendingPerformanceEvents.removeAll(keepingCapacity: false)
    droppedPerformanceEvents = 0
    return drain
  }

  private mutating func enqueueClockEvent(_ event: SCMIClockEvent) {
    if pendingClockEvents.count < Self.maximumPendingClockEvents {
      pendingClockEvents.append(event)
    } else {
      droppedClockEvents += 1
    }
  }

  private mutating func enqueueResetEvent(_ event: SCMIResetEvent) {
    if pendingResetEvents.count < Self.maximumPendingResetEvents {
      pendingResetEvents.append(event)
    } else {
      droppedResetEvents += 1
    }
  }

  /// Whether a completed rate is one the immutable description says the
  /// clock can synthesize. Requested rates deliberately do not use this:
  /// coordination evidence can describe a request the platform has not yet
  /// accepted or rejected.
  private static func clockRatesContain(_ rates: ClockRates, hertz: UInt64) -> Bool {
    switch rates {
    case .discrete(let values): return values.contains(hertz)
    case .range(let lowest, let highest, let step):
      guard hertz >= lowest, hertz <= highest else { return false }
      guard step != 0 else { return hertz == lowest }
      return (hertz - lowest) % step == 0
    }
  }

  /// Validates and queues one clock notification. Both forms carry agent,
  /// clock and the rate's exact little-endian low/high word pair.
  mutating func acceptClockNotification(_ event: SCMIEventMessage) throws(DriverError) -> Bool {
    guard event.type == SCMIEventMessage.notification,
      event.protocolID == SCMIProtocolID.clock
    else { return false }
    guard event.message == 0 || event.message == 1 else { return false }
    guard event.values.count == 4 else {
      throw .hardware(
        UInt32(event.values.count), "the platform's clock notification is malformed")
    }
    let agent = event.values[0]
    guard let clocks, event.values[1] < UInt32(clocks.count) else { return false }
    let clock = Int(event.values[1])
    let hertz = UInt64(event.values[2]) | UInt64(event.values[3]) << 32
    switch event.message {
    case 0:
      guard rateNotificationClocks.contains(clock) else { return false }
      guard let description = clockDescriptions[clock] else {
        throw .hardware(event.values[1], "the platform's clock notification is undescribed")
      }
      guard Self.clockRatesContain(description.rates, hertz: hertz) else {
        throw .hardware(event.values[2], "the platform's clock rate is not one it describes")
      }
      enqueueClockEvent(.rateChanged(clock: clock, agent: agent, hertz: hertz))
    default:
      guard rateRequestNotificationClocks.contains(clock) else { return false }
      enqueueClockEvent(.rateChangeRequested(clock: clock, agent: agent, requestedHertz: hertz))
    }
    return true
  }

  /// The common exact subscription shape of the two clock notification
  /// commands. Discovery requires the immutable attributes bit, optional
  /// command evidence and four words of event-lane payload capacity.
  private mutating func setClockNotifications(
    clock: Int, enabled: Bool, requested: Bool
  ) throws(DriverError) {
    let id = try resource(clocks, clock, "clock")
    _ = try describe(clock: clock)
    let supported = requested
      ? clockRateChangeRequestedNotificationSupport[clock] == true
      : clockRateChangeNotificationSupport[clock] == true
    guard supported else {
      throw .unsupported(
        requested
          ? "the clock has no rate-request notifications"
          : "the clock has no rate-change notifications")
    }
    guard let eventChannel = events, eventChannel.capacity >= 4 else {
      throw .unsupported("the platform interface has no event lane for a clock notification")
    }
    let message = requested ? Clock.rateChangeRequestedNotify : Clock.rateNotify
    guard try notificationCommandImplemented(
      SCMIProtocolID.clock, message, "subscribing to clock-rate notifications")
    else {
      throw .unsupported("the platform has no clock-rate notification command")
    }
    _ = try channel.call(
      SCMIProtocolID.clock, message, [id, enabled ? 1 : 0],
      "subscribing to clock-rate notifications")
    if requested {
      if enabled { rateRequestNotificationClocks.insert(clock) } else { rateRequestNotificationClocks.remove(clock) }
    } else {
      if enabled { rateNotificationClocks.insert(clock) } else { rateNotificationClocks.remove(clock) }
    }
  }

  /// Subscribes or unsubscribes this agent to completed rate transitions.
  mutating func setClockRateNotifications(clock: Int, enabled: Bool) throws(DriverError) {
    try setClockNotifications(clock: clock, enabled: enabled, requested: false)
  }

  /// Subscribes or unsubscribes this agent to rate changes requested by
  /// another agent or the platform itself.
  mutating func setClockRateRequestNotifications(clock: Int, enabled: Bool) throws(DriverError) {
    try setClockNotifications(clock: clock, enabled: enabled, requested: true)
  }

  /// Removes all clock events already copied out of the event lane. This
  /// is local driver state, not a platform command.
  mutating func takeClockEvents() -> SCMIClockEventDrain {
    let drain = SCMIClockEventDrain(events: pendingClockEvents, dropped: droppedClockEvents)
    pendingClockEvents.removeAll(keepingCapacity: false)
    droppedClockEvents = 0
    return drain
  }

  /// Decode one reset state exactly: architectural reset is valid only as
  /// cold reset zero, while an implementation-defined reset uses bit 31
  /// and carries an opaque identifier in the low bits.
  static func resetState(wire state: UInt32) throws(DriverError) -> SCMIResetState {
    if state == 0 { return .cold }
    guard state & 0x8000_0000 != 0 else {
      throw .hardware(state, "the platform's reset state is reserved")
    }
    return .implementationDefined(identifier: state & 0x7fff_ffff)
  }

  /// Validates and queues one reset notification. The payload is exactly
  /// agent, domain and reset state.
  mutating func acceptResetNotification(_ event: SCMIEventMessage) throws(DriverError) -> Bool {
    guard event.type == SCMIEventMessage.notification,
      event.protocolID == SCMIProtocolID.reset, event.message == 0
    else { return false }
    guard event.values.count == 3 else {
      throw .hardware(UInt32(event.values.count), "the platform's reset notification is malformed")
    }
    guard let resets, event.values[1] < UInt32(resets.count) else { return false }
    let reset = Int(event.values[1])
    guard notificationResets.contains(reset) else { return false }
    let state = try Self.resetState(wire: event.values[2])
    enqueueResetEvent(SCMIResetEvent(reset: reset, agent: event.values[0], state: state))
    return true
  }

  /// Subscribes or unsubscribes this agent to resets of one domain. The
  /// optional command is discovered explicitly, the domain must advertise
  /// notification support, and the event lane must carry the three-word
  /// payload.
  mutating func setResetNotifications(reset: Int, enabled: Bool) throws(DriverError) {
    let id = try resource(resets, reset, "reset")
    let wire = try resetWireDescription(reset: reset)
    guard wire.notifications else {
      throw .unsupported("the reset domain has no reset notifications")
    }
    guard let eventChannel = events, eventChannel.capacity >= 3 else {
      throw .unsupported("the platform interface has no event lane for a reset notification")
    }
    guard try notificationCommandImplemented(
      SCMIProtocolID.reset, Reset.notify, "subscribing to reset notifications")
    else {
      throw .unsupported("the platform has no reset notification command")
    }
    _ = try channel.call(
      SCMIProtocolID.reset, Reset.notify, [id, enabled ? 1 : 0],
      "subscribing to reset notifications")
    if enabled { notificationResets.insert(reset) } else { notificationResets.remove(reset) }
  }

  /// Removes all reset events already copied out of the event lane. This
  /// is local driver state, not a platform command.
  mutating func takeResetEvents() -> SCMIResetEventDrain {
    let drain = SCMIResetEventDrain(events: pendingResetEvents, dropped: droppedResetEvents)
    pendingResetEvents.removeAll(keepingCapacity: false)
    droppedResetEvents = 0
    return drain
  }
}
