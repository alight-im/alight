// The SCMI system-power protocol behind the channel (Arm DEN 0056): the
// whole system's terminal transitions. This system is the agent that asks;
// the platform performs the transition and the command's answer, when one
// comes at all, is the last thing the channel carries before it. Only the
// synchronous set and get commands are used: the notification subscription
// needs the platform's own channel to the agent, which this transport
// composition does not have, so it is never requested.

import TarwinDeviceKit

/// The states the wire defines. Power-up is evidence the platform reports,
/// never a transition this system can ask for: it is already running.
public enum SCMISystemPowerState: Equatable, Sendable {
  case shutdown
  case coldReset
  case warmReset
  case powerUp
  case suspend
  /// A state outside the specification's defined values. Asking for one
  /// is refused before the platform is; reading one is malformed evidence.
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

extension SCMIPlatform {
  enum SystemPowerWire {
    static let stateSet: UInt8 = 0x3
    static let stateGet: UInt8 = 0x4
    /// A set's flags: bit zero asks for the graceful form of the
    /// transition, every other bit is reserved and never sent.
    static let graceful: UInt32 = 1 << 0
  }

  /// The state the platform last put the system in or is putting it in,
  /// as the platform reports it. A value outside the specification's
  /// states is malformed evidence rather than a guess.
  mutating func systemPowerState() throws(DriverError) -> SCMISystemPowerState {
    guard systemPower != nil else {
      throw .unsupported("the platform has no system-power protocol")
    }
    let answer = try channel.call(
      SCMIProtocolID.systemPower, SystemPowerWire.stateGet, atLeast: 1, "the system power state")
    let state = SCMISystemPowerState(wireValue: answer[0])
    if case .other = state {
      throw .hardware(answer[0], "the platform's system power state is not one the wire defines")
    }
    return state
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
