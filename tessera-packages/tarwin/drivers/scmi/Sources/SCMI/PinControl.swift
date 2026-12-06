// Pin control through SCMI. The protocol speaks in pins, groups and
// functions; the PinControl family speaks in firmware states. Firmware's
// device-tree states name those resources by string, and the platform layer
// resolves the names through the resource descriptions the platform itself
// reports before applying the states with the family's pin-ownership rules.

import PlatformServices
import TarwinDeviceKit

/// One firmware pin-control state as the device tree describes it. `pins`
/// are individually named pins and `groups` groups whose member pins the
/// state holds; both are the platform's resource-name strings, not protocol
/// numbers. `function` is the platform function selected for those pins and
/// groups; nil leaves multiplexing alone. The one `configuration` applies to
/// every pin and group of the state, as the generic pin-control binding
/// describes it.
public struct SCMIPinControlStateDescription: Equatable, Sendable {
  public let name: String
  /// The phandle consumers use for the state, when firmware gives one.
  public let firmwareHandle: UInt32?
  public let pins: [String]
  public let groups: [String]
  public let function: String?
  public let configuration: PinConfiguration

  public init(
    name: String, firmwareHandle: UInt32? = nil, pins: [String] = [], groups: [String] = [],
    function: String? = nil, configuration: PinConfiguration = PinConfiguration()
  ) {
    self.name = name
    self.firmwareHandle = firmwareHandle
    self.pins = pins
    self.groups = groups
    self.function = function
    self.configuration = configuration
  }
}

/// A state after its resource names have been resolved against the platform.
struct SCMIResolvedPinControlStateDescription: Equatable, Sendable {
  let name: String
  let firmwareHandle: UInt32?
  let pins: [Int]
  let groups: [Int]
  let function: Int?
  let configuration: PinConfiguration
}

/// The pin-control firmware description of one SCMI interface. State order
/// is the controller's state numbering; handles are only lookup keys and do
/// not reorder it.
public struct SCMIPinControlDescription: Equatable, Sendable {
  public let states: [SCMIPinControlStateDescription]
  public init(states: [SCMIPinControlStateDescription] = []) {
    self.states = states
  }
}

/// The `PinControl` family's SCMI implementation. The shared agent
/// serializes every command and lifecycle refusal; the platform object owns
/// the selected-state inventory.
public struct SCMIPins: PinController {
  let agent: SCMIAgent
  public let pinCount: Int
  public let stateCount: Int

  public func describe(pin: Int) -> Result<PinDescription, DriverError> {
    agent.running { platform throws(DriverError) in try platform.describe(pin: pin) }
  }

  public func describe(state: Int) -> Result<PinStateDescription, DriverError> {
    agent.running { platform throws(DriverError) in try platform.describePinState(state: state) }
  }

  public func state(firmwareHandle: UInt32) -> Result<Int, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.pinState(firmwareHandle: firmwareHandle)
    }
  }

  public func holder(pin: Int) -> Result<Int?, DriverError> {
    agent.running { platform throws(DriverError) in try platform.pinHolder(pin: pin) }
  }

  public func select(state: Int, replacing: Int?) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.selectPinState(state: state, replacing: replacing)
    }
  }

  public func select(states: [Int], replacing: [Int]) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.selectPinStates(states: states, replacing: replacing)
    }
  }

  public func release(state: Int) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in try platform.releasePinState(state: state) }
  }

  public func multiplexer(pin: Int) -> Result<UInt32, DriverError> {
    agent.running { platform throws(DriverError) in try platform.pinMultiplexer(pin: pin) }
  }

  public func configuration(pin: Int) -> Result<PinConfiguration, DriverError> {
    agent.running { platform throws(DriverError) in try platform.pinConfiguration(pin: pin) }
  }

  public func configure(pin: Int, _ change: PinConfiguration) -> Result<Void, DriverError> {
    agent.running { platform throws(DriverError) in
      try platform.configurePin(pin: pin, change)
    }
  }
}
