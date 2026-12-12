// The SCMI system-power protocol behind the channel (Arm DEN 0056): the
// whole system's terminal transitions. This system is the agent that asks;
// the platform performs the transition and the command's answer, when one
// comes at all, is the last thing the channel carries before it. The
// transition notifier uses the agent-directed lane after the exact
// subscription command when the interface composition supplies that lane.

import TarwinDeviceKit

/// The states the wire defines. Power-up is evidence the platform reports,
/// never a transition this system can ask for: it is already running.
public enum SCMISystemPowerState: Equatable, Sendable {
  case shutdown
  case coldReset
  case warmReset
  case powerUp
  case suspend
  /// A vendor-defined state. Asking for one is refused before the
  /// platform is because vendor-defined transitions can carry extra
  /// parameters this generic surface cannot represent; reading or receiving
  /// one is preserved as exact opaque evidence. Reserved low values are
  /// still malformed evidence and never become this case.
  case other(UInt32)

  var wireValue: UInt32 {
    switch self {
    case .shutdown: return 0
    case .coldReset: return 1
    case .warmReset: return 2
    case .powerUp: return 3
    case .suspend: return 4
    case .other(let value): return value
    }
  }

  init(wireValue: UInt32) {
    switch wireValue {
    case 0: self = .shutdown
    case 1: self = .coldReset
    case 2: self = .warmReset
    case 3: self = .powerUp
    case 4: self = .suspend
    default: self = .other(wireValue)
    }
  }
}

/// One platform-initiated system-power transition notification. `agent`
/// is the wire's identifier of the agent that caused the request. The
/// timeout exists only for a graceful shutdown; zero there is no timeout,
/// so it is nil rather than a deadline of zero milliseconds.
public struct SCMISystemPowerEvent: Equatable, Sendable {
  public let agent: UInt32
  public let graceful: Bool
  public let state: SCMISystemPowerState
  public let timeoutMilliseconds: UInt32?
  /// Vendor-defined notification parameters after the architected four.
  /// They are empty for every architected state.
  public let vendorParameters: [UInt32]
  public init(
    agent: UInt32, graceful: Bool, state: SCMISystemPowerState,
    timeoutMilliseconds: UInt32?, vendorParameters: [UInt32] = []
  ) {
    self.agent = agent
    self.graceful = graceful
    self.state = state
    self.timeoutMilliseconds = timeoutMilliseconds
    self.vendorParameters = vendorParameters
  }
}

/// Events removed from the system-power controller's bounded queue.
/// `dropped` is the number discarded since the previous drain because the
/// queue was full; discarding a whole event never leaves a partial one.
public struct SCMISystemPowerEventDrain: Equatable, Sendable {
  public let events: [SCMISystemPowerEvent]
  public let dropped: UInt64
  public init(events: [SCMISystemPowerEvent], dropped: UInt64) {
    self.events = events
    self.dropped = dropped
  }
}

extension SCMIPlatform {
  enum SystemPowerWire {
    static let stateSet: UInt8 = 0x3
    static let stateGet: UInt8 = 0x4
    static let stateNotify: UInt8 = 0x5
    /// A set's flags: bit zero asks for the graceful form of the
    /// transition, every other bit is reserved and never sent.
    static let graceful: UInt32 = 1 << 0
  }

  /// The state the platform last put the system in or is putting it in,
  /// as the platform reports it. Vendor-defined states are opaque evidence;
  /// the specification's reserved low values are malformed evidence rather
  /// than a guess.
  mutating func systemPowerState() throws(DriverError) -> SCMISystemPowerState {
    guard systemPower != nil else {
      throw .unsupported("the platform has no system-power protocol")
    }
    let answer = try channel.call(
      SCMIProtocolID.systemPower, SystemPowerWire.stateGet, atLeast: 1, "the system power state")
    let state = SCMISystemPowerState(wireValue: answer[0])
    if case .other(let value) = state, value & 0x8000_0000 == 0 {
      throw .hardware(answer[0], "the platform's system power state is reserved")
    }
    return state
  }

  /// Validates and queues one system-power notification. False means the
  /// message is not notifier evidence this agent subscribed to. Architected
  /// states carry exactly agent, flags, state and timeout words; reserved flag
  /// bits, a reserved low state, or timeout evidence outside the graceful
  /// shutdown case in which the field is valid are malformed platform
  /// evidence.
  mutating func acceptSystemPowerNotification(_ event: SCMIEventMessage) throws(DriverError) -> Bool {
    guard event.type == SCMIEventMessage.notification,
      event.protocolID == SCMIProtocolID.systemPower
    else { return false }
    guard event.message == 0 else { return false }
    guard systemPowerNotificationsEnabled else { return false }
    guard event.values.count >= 4 else {
      throw .hardware(
        UInt32(event.values.count), "the platform's system-power notification is malformed")
    }
    let agent = event.values[0]
    let flags = event.values[1]
    guard flags & ~SystemPowerWire.graceful == 0 else {
      throw .hardware(flags, "the platform's system-power notification flags are reserved")
    }
    let graceful = flags & SystemPowerWire.graceful != 0
    let state = SCMISystemPowerState(wireValue: event.values[2])
    var vendorDefined = false
    if case .other(let value) = state {
      guard value & 0x8000_0000 != 0 else {
        throw .hardware(event.values[2], "the platform's system-power notification state is reserved")
      }
      vendorDefined = true
    }
    // Architected states have exactly the four words the specification
    // defines. Vendor-defined states may have extra parameters after them;
    // this generic surface preserves the architected prefix exactly and
    // keeps the vendor suffix opaque rather than mistaking it for corruption.
    guard vendorDefined || event.values.count == 4 else {
      throw .hardware(
        UInt32(event.values.count), "the platform's system-power notification is malformed")
    }
    let timeout = event.values[3]
    let timeoutValid = graceful && state == .shutdown
    guard timeoutValid || timeout == 0 else {
      throw .hardware(timeout, "the platform's system-power notification timeout is not valid")
    }
    let notification = SCMISystemPowerEvent(
      agent: agent, graceful: graceful, state: state,
      timeoutMilliseconds: timeoutValid && timeout != 0 ? timeout : nil,
      vendorParameters: vendorDefined ? Array(event.values.dropFirst(4)) : [])
    if pendingSystemPowerEvents.count < Self.maximumPendingSystemPowerEvents {
      pendingSystemPowerEvents.append(notification)
    } else {
      droppedSystemPowerEvents += 1
    }
    return true
  }

  /// Subscribes or unsubscribes this agent to system-power transition
  /// requests. In an OSPM view the subscription command is mandatory, so
  /// the command itself is the availability evidence; a platform refusal is
  /// surfaced exactly. Without the agent-directed lane no notification
  /// could ever be delivered, so the subscription is refused locally.
  mutating func setSystemPowerNotifications(enabled: Bool) throws(DriverError) {
    guard systemPower != nil else {
      throw .unsupported("the platform has no system-power protocol")
    }
    guard let eventChannel = events, eventChannel.capacity >= 4 else {
      throw .unsupported("the platform interface has no event lane for a system-power notification")
    }
    _ = try channel.call(
      SCMIProtocolID.systemPower, SystemPowerWire.stateNotify,
      [enabled ? 1 : 0], "subscribing to system-power notifications")
    systemPowerNotificationsEnabled = enabled
  }

  /// Removes all system-power events already copied out of the event lane.
  /// This is local driver state, not a platform command.
  mutating func takeSystemPowerEvents() -> SCMISystemPowerEventDrain {
    let drain = SCMISystemPowerEventDrain(
      events: pendingSystemPowerEvents, dropped: droppedSystemPowerEvents)
    pendingSystemPowerEvents.removeAll(keepingCapacity: false)
    droppedSystemPowerEvents = 0
    return drain
  }

  /// Asks the platform to put the whole system into `state`. Power-up is
  /// not a transition a running system can ask for, and a state outside
  /// the specification's values is refused before the platform is asked.
  /// `graceful` is the wire's one flag: the platform may take the time to
  /// wind down cleanly, where it can, rather than cutting the power. The
  /// command is synchronous: a platform that only transitions after
  /// answering refuses it, because this channel has no delayed answers.
  mutating func setSystemPowerState(
    _ state: SCMISystemPowerState, graceful: Bool
  ) throws(DriverError) {
    guard systemPower != nil else {
      throw .unsupported("the platform has no system-power protocol")
    }
    switch state {
    case .shutdown, .coldReset, .warmReset, .suspend: break
    case .powerUp:
      throw .invalidRequest("power-up is not a system power transition this system can ask for")
    case .other:
      throw .invalidRequest("the system power state is not one the wire defines")
    }
    _ = try channel.call(
      SCMIProtocolID.systemPower, SystemPowerWire.stateSet,
      [graceful ? SystemPowerWire.graceful : 0, state.wireValue],
      "setting the system power state")
  }
}
