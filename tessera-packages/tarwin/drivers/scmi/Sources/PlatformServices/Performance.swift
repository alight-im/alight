// The `Performance` family (DeviceKit.md section 14.3): how fast a
// performance domain — a group of processors or another engine whose pace
// the platform controls as one — is allowed to run. A domain's pace is a
// level on the platform's own scale, ordered low to high, each with what
// it costs in power. The manager is the only client: the ceiling and floor
// it keeps a domain inside are the limits, the pace it asks for the level.
// As with the other platform services, a domain that does not exist is
// `invalidRequest`, an operation the domain does not have is `unsupported`,
// and everything is `deviceRemoved` once the controller is gone.

import TarwinDeviceKit

/// The unit a domain's power costs are in. Every domain of one controller
/// shares it.
public enum PerformancePowerScale: Equatable, Sendable {
  case milliwatts
  case microwatts
  /// A scale of the platform's own: the costs order the levels but measure
  /// nothing.
  case unitless
}

/// One pace a domain can run at, lowest cost first in its domain's table.
public struct PerformanceLevel: Equatable, Sendable {
  /// The selector `setLevel` takes and `level` answers.
  public let level: UInt32
  /// What running at this pace costs, in the controller's power scale.
  public let powerCost: UInt32
  /// The longest a change to this pace takes, in microseconds.
  public let transitionLatencyMicroseconds: UInt32
  /// The frequency the platform says the pace means, where it says one.
  public let indicativeFrequencyKilohertz: UInt32?
  public init(
    level: UInt32, powerCost: UInt32, transitionLatencyMicroseconds: UInt32,
    indicativeFrequencyKilohertz: UInt32? = nil
  ) {
    self.level = level
    self.powerCost = powerCost
    self.transitionLatencyMicroseconds = transitionLatencyMicroseconds
    self.indicativeFrequencyKilohertz = indicativeFrequencyKilohertz
  }
}

public struct PerformanceDomainDescription: Equatable, Sendable {
  public let name: String
  /// The paces the domain can run at, lowest first.
  public let levels: [PerformanceLevel]
  /// The pace the platform sustains the domain at, where it says one.
  public let sustainedPerformanceLevel: UInt32?
  /// The frequency that pace means, where the platform says both.
  public let sustainedFrequencyKilohertz: UInt32?
  public init(
    name: String, levels: [PerformanceLevel], sustainedPerformanceLevel: UInt32?,
    sustainedFrequencyKilohertz: UInt32?
  ) {
    self.name = name
    self.levels = levels
    self.sustainedPerformanceLevel = sustainedPerformanceLevel
    self.sustainedFrequencyKilohertz = sustainedFrequencyKilohertz
  }
}

/// The ceiling and floor a domain is kept inside, as levels. A nil side is
/// no limit on that side.
public struct PerformanceLimits: Equatable, Sendable {
  public let lower: UInt32?
  public let upper: UInt32?
  public init(lower: UInt32?, upper: UInt32?) {
    self.lower = lower
    self.upper = upper
  }
}

public protocol PerformanceController: Sendable {
  var domainCount: Int { get }
  /// The unit every domain's power costs are in.
  var powerScale: PerformancePowerScale { get }
  func describe(domain: Int) -> Result<PerformanceDomainDescription, DriverError>
  /// The pace the domain runs at now.
  func level(domain: Int) -> Result<UInt32, DriverError>
  /// Asks for a pace; the domain runs at it when this returns. The level
  /// has to be one of the domain's described levels.
  func setLevel(domain: Int, level: UInt32) -> Result<Void, DriverError>
  func limits(domain: Int) -> Result<PerformanceLimits, DriverError>
  /// Keeps the domain inside the ceiling and floor; nil takes that side's
  /// limit away. A limit that is set has to be one of the domain's levels.
  func setLimits(domain: Int, _ limits: PerformanceLimits) -> Result<Void, DriverError>
}

public enum PerformanceFamily: DeviceKitFamilyType {
  public static let familyName = "Performance"
  public typealias Implementation = any PerformanceController
  public typealias Client = any PerformanceController
}
