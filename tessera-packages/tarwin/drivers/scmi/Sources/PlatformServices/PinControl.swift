// The `PinControl` family (DeviceKit.md section 14.3): which signal each of
// a SoC's pins carries, and how the pin is wired to it electrically.
//
// Firmware does not name a pin to the device that uses it. It names a
// state: a node below the controller that lists pins with the function
// each takes, which the device's `pinctrl-0`, `pinctrl-1`, … point at.
// So the unit the manager works in is the state, a number on the
// controller found from the handle firmware uses for it. A state that is
// selected holds its pins: no other state can take one of them until it
// is released or replaced, which is what keeps two devices off one pin.
//
// As with the other platform services, the manager is the only client; a
// number that does not exist is `invalidRequest`, something the controller
// cannot do is `unsupported`, and everything is `deviceRemoved` once the
// controller is gone.

import TarwinDeviceKit

/// The resistor a pin is held by when nothing drives it.
public enum PinBias: Equatable, Sendable, CaseIterable {
  case none
  case pullUp
  case pullDown
}

/// The electrical configuration of a pin. A nil member is one the
/// controller does not have for the pin (when read) or that is left as it
/// is (when set). Strengths, rates and modes are in the controller's own
/// steps, as firmware gives them.
public struct PinConfiguration: Equatable, Sendable {
  public var bias: PinBias?
  /// Whether the input has hysteresis.
  public var inputSchmitt: Bool?
  public var driveStrength: UInt32?
  public var slewRate: UInt32?
  public var lowPowerMode: UInt32?

  public init(
    bias: PinBias? = nil, inputSchmitt: Bool? = nil, driveStrength: UInt32? = nil,
    slewRate: UInt32? = nil, lowPowerMode: UInt32? = nil
  ) {
    self.bias = bias
    self.inputSchmitt = inputSchmitt
    self.driveStrength = driveStrength
    self.slewRate = slewRate
    self.lowPowerMode = lowPowerMode
  }

  public var isEmpty: Bool { self == PinConfiguration() }
}

public struct PinDescription: Equatable, Sendable {
  public let name: String
  public init(name: String) { self.name = name }
}

public struct PinStateDescription: Equatable, Sendable {
  public let name: String
  /// What firmware calls the state where a device refers to it (a device
  /// tree phandle); nil for a state nothing can refer to.
  public let firmwareHandle: UInt32?
  /// The pins the state holds while selected, lowest first.
  public let pins: [Int]
  /// The configuration the state gives each of its pins.
  public let configuration: PinConfiguration
  public init(name: String, firmwareHandle: UInt32?, pins: [Int], configuration: PinConfiguration) {
    self.name = name
    self.firmwareHandle = firmwareHandle
    self.pins = pins
    self.configuration = configuration
  }
}

public protocol PinController: Sendable {
  var pinCount: Int { get }
  var stateCount: Int { get }
  func describe(pin: Int) -> Result<PinDescription, DriverError>
  func describe(state: Int) -> Result<PinStateDescription, DriverError>
  /// The state firmware refers to by `firmwareHandle`.
  func state(firmwareHandle: UInt32) -> Result<Int, DriverError>
  /// The selected state that holds the pin, if one does.
  func holder(pin: Int) -> Result<Int?, DriverError>

  /// Puts the state's pins on its functions with its configuration. Every
  /// pin has to be free, or held by `replacing`, a selected state that is
  /// released by the same call (a device going from its default state to
  /// its sleep state); otherwise nothing is changed. Selecting a state
  /// that is selected changes nothing.
  func select(state: Int, replacing: Int?) -> Result<Void, DriverError>

  /// Puts several states' pins on their functions with their
  /// configurations as one ownership transition. This is the exact shape of
  /// a device-tree `pinctrl-N` property that lists more than one state node
  /// below the same controller: the states are simultaneous, not independent
  /// ownership leases which may be applied in an order the caller chooses.
  ///
  /// `replacing` is the complete set of states of the previous position on
  /// this controller. Every one of them must be selected. A state present in
  /// both lists is kept and, as with the singular operation, is not rewritten.
  /// Duplicates, overlapping pins in two different target states, unselected
  /// replacement states and target pins held by anything outside `replacing`
  /// are refused before the first hardware-visible command. An empty target
  /// releases the replacement set; equal target and replacement sets change
  /// nothing. A hardware failure after the first write is device evidence and
  /// is never hidden as a clean rollback, but ownership conflicts never use
  /// partial writes as their discovery mechanism.
  func select(states: [Int], replacing: [Int]) -> Result<Void, DriverError>

  /// Lets the state's pins go. A controller that has a function for
  /// unused pins puts them on it.
  func release(state: Int) -> Result<Void, DriverError>

  /// The function selector the pin has now, as the controller counts it.
  func multiplexer(pin: Int) -> Result<UInt32, DriverError>
  func configuration(pin: Int) -> Result<PinConfiguration, DriverError>
  /// Changes the members of the pin's configuration that are not nil.
  func configure(pin: Int, _ change: PinConfiguration) -> Result<Void, DriverError>
}

/// The GPIO-muxing surface a pin controller may have beside the state
/// surface. Device-tree `gpio-ranges` evidence is in pins: a GPIO line
/// number belongs to the GPIO controller, while the pin number is in this
/// controller's own numbering. The manager requests the pin before it
/// hands the corresponding GPIO line to a consumer and releases it when
/// that assignment ends. Requesting is ownership, not merely a write: a
/// pin already held by a firmware state or by GPIO is refused without
/// touching its register, and a state that names a GPIO-held pin is
/// refused atomically as any other conflicting state is.
///
/// This is a separate protocol because not every pin-control transport
/// can represent the binding. Implementations returned as the
/// `PinControl` family may be cast to it when firmware says the GPIO
/// controller has a range behind the pin controller.
public protocol PinGPIOController: Sendable {
  /// Muxes `pin` to the GPIO function firmware assigns it. The pin number
  /// is the pin controller's local number, not a GPIO line number. The
  /// result is `invalidRequest` when no GPIO range covers the pin or the
  /// pin is already held, and nothing is written in either case.
  func requestGPIO(pin: Int) -> Result<Void, DriverError>
  /// Releases a pin `requestGPIO` holds. With a function for unused pins
  /// the controller parks the pin there; otherwise its mux is left as it
  /// is. Releasing a state-held or unheld pin is `invalidRequest` and
  /// writes nothing.
  func releaseGPIO(pin: Int) -> Result<Void, DriverError>
}

public enum PinControlFamily: DeviceKitFamilyType {
  public static let familyName = "PinControl"
  public typealias Implementation = any PinController
  public typealias Client = any PinController
}
