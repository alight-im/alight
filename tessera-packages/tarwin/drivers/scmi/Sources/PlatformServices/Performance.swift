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

/// One quality-of-service control type. Architected identities are the
/// SCMI performance protocol's priority, efficiency-defined-performance
/// and operational-mode controls; OEM identities are opaque selectors in
/// the platform's own range.
public enum PerformanceQoSType: Equatable, Hashable, Sendable {
  case relativePriority
  case proportionalPriority
  case efficiencyDefinedPerformance
  case operationalMode
  /// A bit in the platform's OEM type range.
  case oem(UInt8)
}

/// The specialization of one quality-of-service control type. `none` is
/// the wire's absence of a subtype; the architected priority and
/// efficiency-defined-performance subtypes are associated only with their
/// types, while an OEM subtype's meaning is the platform's own.
public enum PerformanceQoSSubtype: Equatable, Hashable, Sendable {
  case none
  case boost
  case throttle
  case boostAndThrottle
  case efficiencyDefinedPerformance8Bit
  /// A bit in the platform's OEM subtype range.
  case oem(UInt8)
}

/// The exact type-and-subtype identity of one quality-of-service control.
/// The value is also the descriptor that crosses the SCMI wire; clients use
/// the identity the domain description gives them rather than constructing
/// wire bits by hand.
public struct PerformanceQoSCapability: Equatable, Hashable, Sendable {
  public let type: PerformanceQoSType
  public let subtype: PerformanceQoSSubtype

  public init?(type: PerformanceQoSType, subtype: PerformanceQoSSubtype) {
    if case .oem(let bit) = type, bit >= 8 { return nil }
    if case .oem(let bit) = subtype, bit >= 8 { return nil }
    switch subtype {
    case .boost, .throttle, .boostAndThrottle:
      guard type == .relativePriority || type == .proportionalPriority else { return nil }
    case .efficiencyDefinedPerformance8Bit:
      guard type == .efficiencyDefinedPerformance else { return nil }
    case .none, .oem(_):
      break
    }
    self.type = type
    self.subtype = subtype
  }

  /// The SCMI performance capability descriptor: type range, one type bit,
  /// subtype range and at most one subtype bit. Reserved architected type
  /// and subtype bits are not capabilities this family can name.
  public init?(descriptor: UInt32) {
    guard descriptor & 0x7f00_7f00 == 0 else { return nil }
    let typeBitmap = UInt8(truncatingIfNeeded: descriptor >> 16)
    guard typeBitmap != 0, typeBitmap & (typeBitmap &- 1) == 0 else { return nil }
    let subtypeBitmap = UInt8(truncatingIfNeeded: descriptor)
    guard subtypeBitmap & (subtypeBitmap &- 1) == 0 else { return nil }
    let typeBit = UInt8(typeBitmap.trailingZeroBitCount)
    let type: PerformanceQoSType
    if descriptor & (1 << 31) != 0 {
      type = .oem(typeBit)
    } else {
      switch typeBit {
      case 0: type = .relativePriority
      case 1: type = .proportionalPriority
      case 2: type = .efficiencyDefinedPerformance
      case 3: type = .operationalMode
      default: return nil
      }
    }
    let subtype: PerformanceQoSSubtype
    if subtypeBitmap == 0 {
      subtype = .none
    } else if descriptor & (1 << 15) != 0 {
      subtype = .oem(UInt8(subtypeBitmap.trailingZeroBitCount))
    } else {
      switch subtypeBitmap.trailingZeroBitCount {
      case 0:
        subtype =
          type == .efficiencyDefinedPerformance ? .efficiencyDefinedPerformance8Bit : .boost
      case 1: subtype = .throttle
      case 2: subtype = .boostAndThrottle
      default: return nil
      }
    }
    self.init(type: type, subtype: subtype)
  }

  public var descriptor: UInt32 {
    let typeBit: UInt8
    let typeOEM: Bool
    switch type {
    case .relativePriority: typeBit = 0; typeOEM = false
    case .proportionalPriority: typeBit = 1; typeOEM = false
    case .efficiencyDefinedPerformance: typeBit = 2; typeOEM = false
    case .operationalMode: typeBit = 3; typeOEM = false
    case .oem(let bit): typeBit = bit; typeOEM = true
    }
    let subtypeBit: UInt8?
    let subtypeOEM: Bool
    switch subtype {
    case .none: subtypeBit = nil; subtypeOEM = false
    case .boost: subtypeBit = 0; subtypeOEM = false
    case .throttle: subtypeBit = 1; subtypeOEM = false
    case .boostAndThrottle: subtypeBit = 2; subtypeOEM = false
    case .efficiencyDefinedPerformance8Bit: subtypeBit = 0; subtypeOEM = false
    case .oem(let bit): subtypeBit = bit; subtypeOEM = true
    }
    var descriptor = UInt32(typeOEM ? 1 << 31 : 0) | UInt32(1) << (16 + UInt32(typeBit))
    if let subtypeBit {
      descriptor |= UInt32(subtypeOEM ? 1 << 15 : 0) | UInt32(1) << UInt32(subtypeBit)
    }
    return descriptor
  }
}

/// The immutable description of one control a domain implements. The
/// attribute's exact meaning belongs to the type; for the architected
/// types it is the maximum value the platform applies, except that zero on
/// a priority type means no finite maximum.
public struct PerformanceQoSCapabilityDescription: Equatable, Sendable {
  public let capability: PerformanceQoSCapability
  public let attribute: UInt32
  public let name: String

  public init(capability: PerformanceQoSCapability, attribute: UInt32, name: String) {
    self.capability = capability
    self.attribute = attribute
    self.name = name
  }

  public var maximumValue: UInt32? {
    switch capability.type {
    case .relativePriority, .proportionalPriority:
      return attribute == 0 ? nil : attribute
    case .efficiencyDefinedPerformance: return attribute
    case .operationalMode: return attribute
    case .oem(_): return nil
    }
  }
}

/// How broadly one quality-of-service reset reaches.
public enum PerformanceQoSResetScope: Equatable, Sendable {
  /// The named domain's own configuration.
  case domain
  /// The named domain and its siblings under the same parent.
  case siblings
  /// Every domain's configuration of the same quality-of-service capability.
  case platform
}

public struct PerformanceDomainDescription: Equatable, Sendable {
  public let name: String
  /// The paces the domain can run at, lowest first. A QoS-only domain has
  /// no pace levels and its table is empty.
  public let levels: [PerformanceLevel]
  /// The pace the platform sustains the domain at, where it says one.
  public let sustainedPerformanceLevel: UInt32?
  /// The frequency that pace means, where the platform says both.
  public let sustainedFrequencyKilohertz: UInt32?
  /// The pace the platform guarantees irrespective of sustainability,
  /// where it says one.
  public let guaranteedPerformanceLevel: UInt32?
  /// The quality-of-service controls the domain implements.
  public let qosCapabilities: [PerformanceQoSCapabilityDescription]
  /// The parent domain in the platform's QoS topology, or nil at a root.
  public let qosParent: Int?
  /// Whether the domain exists only to carry QoS controls.
  public let qosOnly: Bool
  /// Whether level zero selects the platform's autonomous pace control.
  public let autonomousPerformance: Bool
  /// Whether the sustained performance level can be reduced.
  public let canReduceSustainedPerformance: Bool
  public init(
    name: String, levels: [PerformanceLevel], sustainedPerformanceLevel: UInt32?,
    sustainedFrequencyKilohertz: UInt32?, guaranteedPerformanceLevel: UInt32? = nil,
    qosCapabilities: [PerformanceQoSCapabilityDescription] = [], qosParent: Int? = nil,
    qosOnly: Bool = false, autonomousPerformance: Bool = false,
    canReduceSustainedPerformance: Bool = false
  ) {
    self.name = name
    self.levels = levels
    self.sustainedPerformanceLevel = sustainedPerformanceLevel
    self.sustainedFrequencyKilohertz = sustainedFrequencyKilohertz
    self.guaranteedPerformanceLevel = guaranteedPerformanceLevel
    self.qosCapabilities = qosCapabilities
    self.qosParent = qosParent
    self.qosOnly = qosOnly
    self.autonomousPerformance = autonomousPerformance
    self.canReduceSustainedPerformance = canReduceSustainedPerformance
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
  /// Asks for a pace; the domain runs at it when this returns. A nonzero
  /// level has to be one of the domain's described levels. On a
  /// non-indexed wire zero selects autonomous platform control when the
  /// description advertises it. On a non-indexed version-4.1 wire without
  /// autonomous control it is an accepted no-change request; an indexed
  /// wire instead carries positions, so zero has no level-control meaning
  /// of its own.
  func setLevel(domain: Int, level: UInt32) -> Result<Void, DriverError>
  /// The effective ceiling and floor. A limit exactly at the table's own
  /// boundary excludes nothing and is therefore reported as nil, the same
  /// canonical form as a platform that publishes no limit there.
  func limits(domain: Int) -> Result<PerformanceLimits, DriverError>
  /// Keeps the domain inside the ceiling and floor; nil takes that side's
  /// limit away. A limit that is set has to be one of the domain's levels.
  func setLimits(domain: Int, _ limits: PerformanceLimits) -> Result<Void, DriverError>
  /// The value in force for one quality-of-service control the domain's
  /// description names.
  func qosConfiguration(
    domain: Int, capability: PerformanceQoSCapability
  ) -> Result<UInt32, DriverError>
  /// Sets one quality-of-service control. The configuration is in force
  /// when this returns. Reserved values of an architected control are
  /// refused before the platform is asked; values beyond a priority
  /// control's finite maximum are the platform's to reduce, exactly as
  /// the protocol specifies.
  func setQoSConfiguration(
    domain: Int, capability: PerformanceQoSCapability, value: UInt32
  ) -> Result<Void, DriverError>
  /// Returns one quality-of-service control to the platform's default over
  /// the chosen scope. The reset is complete when this returns.
  func resetQoSConfiguration(
    domain: Int, capability: PerformanceQoSCapability, scope: PerformanceQoSResetScope
  ) -> Result<Void, DriverError>
  /// Voluntarily lowers the sustained performance level in force for the
  /// domain. The level has to be one the domain describes and no higher
  /// than the platform-specified sustained level in its description; the
  /// operation does not rewrite that described ceiling, so a later request
  /// may revert upward as far as it.
  func reduceSustainedLevel(domain: Int, level: UInt32) -> Result<Void, DriverError>
}

public enum PerformanceFamily: DeviceKitFamilyType {
  public static let familyName = "Performance"
  public typealias Implementation = any PerformanceController
  public typealias Client = any PerformanceController
}
