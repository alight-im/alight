// The platform service families of the power plane (DeviceKit.md section
// 14.3) that a firmware or SoC controller's driver offers: `Clock`,
// `Regulator`, `Reset` and `PowerDomain`. A controller's driver registers
// one implementation per family on its node; each resource is named by its
// number on that controller, which is how firmware names it to the devices
// that depend on it (`clocks = <&controller 3>`). The manager is the only
// client: a device's driver reaches its own clocks, supplies, resets and
// domains through `PowerControl` (DeviceKit.md section 9.2), and the
// manager, which knows every consumer, decides what the controller is asked
// for. A controller does what it was last asked.
//
// On every controller, a resource that does not exist is `invalidRequest`,
// one the platform keeps from this system is `invalidRequest` too, an
// operation the resource does not have is `unsupported`, and everything is
// `deviceRemoved` once the controller is gone.

import TarwinDeviceKit

// MARK: Clock

/// The rates a clock can run at, in hertz.
public enum ClockRates: Equatable, Sendable {
  /// These, lowest first.
  case discrete([UInt64])
  /// `lowest`, then every `step` above it up to `highest`.
  case range(lowest: UInt64, highest: UInt64, step: UInt64)
}

public struct ClockDescription: Equatable, Sendable {
  public let name: String
  public let rates: ClockRates
  public init(name: String, rates: ClockRates) {
    self.name = name
    self.rates = rates
  }
}

/// What a controller does with a rate the clock cannot run at.
public enum ClockRounding: Equatable, Sendable, CaseIterable {
  /// The closest rate below.
  case down
  /// The closest rate above.
  case up
  /// Whichever the controller finds closest.
  case closest
}

public protocol ClockController: Sendable {
  var clockCount: Int { get }
  func describe(clock: Int) -> Result<ClockDescription, DriverError>
  func isEnabled(clock: Int) -> Result<Bool, DriverError>
  func setEnabled(clock: Int, _ enabled: Bool) -> Result<Void, DriverError>
  func rate(clock: Int) -> Result<UInt64, DriverError>
  /// Sets the rate and answers the rate the clock then has.
  func setRate(clock: Int, hertz: UInt64, rounding: ClockRounding) -> Result<UInt64, DriverError>
}

public enum ClockFamily: DeviceKitFamilyType {
  public static let familyName = "Clock"
  public typealias Implementation = any ClockController
  public typealias Client = any ClockController
}

// MARK: Regulator

/// The levels a supply can be set to, in microvolts. A supply can be
/// negative.
public enum RegulatorLevels: Equatable, Sendable {
  case discrete([Int64])
  case range(lowest: Int64, highest: Int64, step: Int64)
}

public struct RegulatorDescription: Equatable, Sendable {
  public let name: String
  public let levels: RegulatorLevels
  public init(name: String, levels: RegulatorLevels) {
    self.name = name
    self.levels = levels
  }
}

public protocol RegulatorController: Sendable {
  var regulatorCount: Int { get }
  func describe(regulator: Int) -> Result<RegulatorDescription, DriverError>
  func isEnabled(regulator: Int) -> Result<Bool, DriverError>
  func setEnabled(regulator: Int, _ enabled: Bool) -> Result<Void, DriverError>
  func voltage(regulator: Int) -> Result<Int64, DriverError>
  func setVoltage(regulator: Int, microvolts: Int64) -> Result<Void, DriverError>
}

public enum RegulatorFamily: DeviceKitFamilyType {
  public static let familyName = "Regulator"
  public typealias Implementation = any RegulatorController
  public typealias Client = any RegulatorController
}

// MARK: Reset

public struct ResetDescription: Equatable, Sendable {
  public let name: String
  /// The longest a reset takes, when the controller says.
  public let latencyMicroseconds: UInt32?
  public init(name: String, latencyMicroseconds: UInt32?) {
    self.name = name
    self.latencyMicroseconds = latencyMicroseconds
  }
}

public protocol ResetController: Sendable {
  var resetCount: Int { get }
  func describe(reset: Int) -> Result<ResetDescription, DriverError>
  /// Holds the reset asserted, or lets it go.
  func setAsserted(reset: Int, _ asserted: Bool) -> Result<Void, DriverError>
  /// A whole reset, asserted and let go by the controller; it has finished
  /// when this returns.
  func pulse(reset: Int) -> Result<Void, DriverError>
}

public enum ResetFamily: DeviceKitFamilyType {
  public static let familyName = "Reset"
  public typealias Implementation = any ResetController
  public typealias Client = any ResetController
}

// MARK: PowerDomain

public enum PowerDomainState: Equatable, Sendable {
  case on
  /// Off, with what was in the domain lost.
  case off
  /// A state of the controller's own, with what it names it; `retains`
  /// says whether what is in the domain is kept.
  case other(identifier: UInt32, retains: Bool)
}

public struct PowerDomainDescription: Equatable, Sendable {
  public let name: String
  public init(name: String) { self.name = name }
}

public protocol PowerDomainController: Sendable {
  var domainCount: Int { get }
  func describe(domain: Int) -> Result<PowerDomainDescription, DriverError>
  func state(domain: Int) -> Result<PowerDomainState, DriverError>
  /// Turns the domain on or off; it is in that state when this returns.
  func setOn(domain: Int, _ on: Bool) -> Result<Void, DriverError>
}

public enum PowerDomainFamily: DeviceKitFamilyType {
  public static let familyName = "PowerDomain"
  public typealias Implementation = any PowerDomainController
  public typealias Client = any PowerDomainController
}
