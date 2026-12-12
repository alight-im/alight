// The SCMI powercap protocol behind the channel (Arm DEN 0056): the power
// ceilings the platform keeps its powercap domains inside, in the power
// unit the domain's attributes publish. A cap change whose domain advertises
// the asynchronous form uses it when the composition carries the
// agent-directed lane: the immediate answer is bare acceptance and the
// delayed response of the same token is the completion. Without that lane
// the command's synchronous form remains the protocol's fallback. The
// fastchannel bits remain discovery evidence, and the change notifications
// need protocol-specific subscription and routing.
//
// Protocol version 2 calls one power averaging interval the PAI and uses
// it both for measurement and enforcement. Version 3 separates the two as
// the measurement averaging interval (MAI) and one capping averaging
// interval (CAI) for every concurrent power limit (CPL). The public shape
// therefore names measurement and capping intervals explicitly; a version-2
// platform simply reports the same PAI evidence for both.

import PlatformServices
import TarwinDeviceKit

/// One concurrent power limit of a powercap domain. Identifier zero is the
/// long-term limit; larger identifiers enforce shorter capping intervals.
public struct PowercapLimitDescription: Equatable, Sendable {
  public let identifier: Int
  /// The name the concurrent-power-limit descriptor carries. It is nil on
  /// a domain without concurrent power capping because such a domain has
  /// no descriptor whose name this could be.
  public let name: String?
  public let canSetCap: Bool
  /// The cap bounds in the domain's power scale, and the grain between
  /// them.
  public let minimumPowerCap: UInt32
  public let maximumPowerCap: UInt32
  public let powerCapStep: UInt32
  /// This limit's capping-averaging-interval bounds in microseconds, and
  /// the grain between them. Zero bounds are no evidence either way.
  public let minimumCaiMicroseconds: UInt32
  public let maximumCaiMicroseconds: UInt32
  public let caiStepMicroseconds: UInt32
  public init(
    identifier: Int, name: String?, canSetCap: Bool, minimumPowerCap: UInt32,
    maximumPowerCap: UInt32, powerCapStep: UInt32, minimumCaiMicroseconds: UInt32,
    maximumCaiMicroseconds: UInt32, caiStepMicroseconds: UInt32
  ) {
    self.identifier = identifier
    self.name = name
    self.canSetCap = canSetCap
    self.minimumPowerCap = minimumPowerCap
    self.maximumPowerCap = maximumPowerCap
    self.powerCapStep = powerCapStep
    self.minimumCaiMicroseconds = minimumCaiMicroseconds
    self.maximumCaiMicroseconds = maximumCaiMicroseconds
    self.caiStepMicroseconds = caiStepMicroseconds
  }
}

/// What one powercap domain is, asked once and kept: the exact bounds the
/// platform answers for, in the controller's power scale.
public struct PowercapDomainDescription: Equatable, Sendable {
  public let name: String
  /// The unit the cap, step, accuracy and measurement values are in.
  public let powerScale: PerformancePowerScale
  /// Whether the domain measures its power draw.
  public let canMeasure: Bool
  /// Whether the measurement averaging interval can be set.
  public let canSetMeasurementAveragingInterval: Bool
  /// The measurement-averaging-interval bounds in microseconds; `step` is
  /// the grain between them. Zero bounds are no evidence either way.
  public let minimumMeasurementAveragingIntervalMicroseconds: UInt32
  public let maximumMeasurementAveragingIntervalMicroseconds: UInt32
  public let measurementAveragingIntervalStepMicroseconds: UInt32
  /// Whether the capping averaging intervals can be set.
  public let canSetCappingAveragingInterval: Bool
  /// The concurrent power limits the cap and capping-interval operations
  /// address. It is never empty: a domain without concurrent power capping
  /// has the single limit identifier zero.
  public let limits: [PowercapLimitDescription]
  /// The power the domain sustains indefinitely, where the platform says
  /// one; zero is no evidence.
  public let sustainablePower: UInt32?
  /// The measurement accuracy in the power scale, where nonzero.
  public let accuracy: UInt32?
  /// The parent domain this one's draw is accounted inside, when the
  /// platform names one.
  public let parent: Int?
  /// Whether any concurrent power limit's cap can be set. A domain whose
  /// limits are all fixed is read-only evidence.
  public var canSetCap: Bool { limits.contains { $0.canSetCap } }
  public init(
    name: String, powerScale: PerformancePowerScale, canMeasure: Bool,
    canSetMeasurementAveragingInterval: Bool,
    minimumMeasurementAveragingIntervalMicroseconds: UInt32,
    maximumMeasurementAveragingIntervalMicroseconds: UInt32,
    measurementAveragingIntervalStepMicroseconds: UInt32,
    canSetCappingAveragingInterval: Bool, limits: [PowercapLimitDescription],
    sustainablePower: UInt32?, accuracy: UInt32?, parent: Int?
  ) {
    self.name = name
    self.powerScale = powerScale
    self.canMeasure = canMeasure
    self.canSetMeasurementAveragingInterval = canSetMeasurementAveragingInterval
    self.minimumMeasurementAveragingIntervalMicroseconds =
      minimumMeasurementAveragingIntervalMicroseconds
    self.maximumMeasurementAveragingIntervalMicroseconds =
      maximumMeasurementAveragingIntervalMicroseconds
    self.measurementAveragingIntervalStepMicroseconds =
      measurementAveragingIntervalStepMicroseconds
    self.canSetCappingAveragingInterval = canSetCappingAveragingInterval
    self.limits = limits
    self.sustainablePower = sustainablePower
    self.accuracy = accuracy
    self.parent = parent
  }
}

/// What measuring a powercap domain gave: the draw and the measurement
/// averaging interval it was taken over, both in the domain's wire units.
public struct PowercapMeasurements: Equatable, Sendable {
  public let power: UInt32
  public let averagingIntervalMicroseconds: UInt32
}

extension SCMIPlatform {
  enum PowercapWire {
    static let domainAttributes: UInt8 = 0x3
    static let capGet: UInt8 = 0x4
    static let capSet: UInt8 = 0x5
    static let maiGet: UInt8 = 0x6
    static let maiSet: UInt8 = 0x7
    static let nameGet: UInt8 = 0x8
    static let measurementsGet: UInt8 = 0x9
    static let cpcAttributes: UInt8 = 0xd
    static let caiGet: UInt8 = 0xe
    static let caiSet: UInt8 = 0xf
    /// The attributes word's asynchronous-cap evidence and the flags word's
    /// asynchronous-form bit. Bit zero of the flags suppresses the delayed
    /// response; this driver never suppresses the completion evidence it
    /// needs before answering the caller.
    static let asynchronousCapSet: UInt32 = 1 << 29
    static let asynchronousSet: UInt32 = 1 << 1
    static let capConfiguration: UInt32 = 1 << 27
    static let monitoring: UInt32 = 1 << 26
    static let maiConfiguration: UInt32 = 1 << 25
    static let caiConfiguration: UInt32 = 1 << 20
    static let extendedName: UInt32 = 1 << 28
    static let concurrentPowerLimits: UInt32 = 0xf << 15
    static let lowReserved: UInt32 = 0x7fff
    static let noParent: UInt32 = 0xffff_ffff
  }
}

/// The immutable wire evidence of one concurrent power limit.
struct PowercapLimitWireDescription: Equatable, Sendable {
  var identifier: UInt32
  var name: String?
  var canSetCap: Bool
  var minimumPowerCap: UInt32
  var maximumPowerCap: UInt32
  var powerCapStep: UInt32
  var minimumCai: UInt32
  var maximumCai: UInt32
  var caiStep: UInt32
}

/// The immutable wire evidence of one powercap domain.
struct PowercapDomainWireDescription: Equatable, Sendable {
  var name: String
  var powerScale: PerformancePowerScale
  var canMeasure: Bool
  var canSetMeasurementAveragingInterval: Bool
  var minimumMeasurementAveragingInterval: UInt32
  var maximumMeasurementAveragingInterval: UInt32
  var measurementAveragingIntervalStep: UInt32
  var canSetCappingAveragingInterval: Bool
  var asynchronousCapSet: Bool
  var limits: [PowercapLimitWireDescription]
  var sustainablePower: UInt32
  var accuracy: UInt32
  var parent: UInt32
}

extension SCMIPlatform {
  private func powercapResource(_ domain: Int) throws(DriverError) -> UInt32 {
    guard let powercap else {
      throw .unsupported("the platform has no powercap domains")
    }
    guard domain >= 0, domain < powercap.count else {
      throw .invalidRequest("the platform has no such powercap domain")
    }
    return UInt32(domain)
  }

  /// A minimum/maximum/step triple as immutable evidence. Values the same
  /// at both ends need no grain; a nonzero grain is required when they do.
  private static func checkedPowercapRange(
    _ minimum: UInt32, _ maximum: UInt32, _ step: UInt32, evidence: UInt32, _ what: String
  ) throws(DriverError) {
    guard minimum <= maximum else {
      throw .hardware(evidence, "the platform's " + what + " ends before it starts")
    }
    guard minimum == maximum || step != 0 else {
      throw .hardware(evidence, "the platform's " + what + " has no grain")
    }
  }

  /// The descriptors of a domain's concurrent power limits. The answer is
  /// paginated in descriptors rather than words; each descriptor is twelve
  /// words and its index in the request is a position in that list, not the
  /// CPL identifier it carries.
  private mutating func powercapConcurrentLimits(
    domain id: UInt32, count expectedCount: Int
  ) throws(DriverError) -> [PowercapLimitWireDescription] {
    var limits: [PowercapLimitWireDescription] = []
    var left: Int?
    do throws(DriverError) {
      while true {
        let answer = try channel.call(
          SCMIProtocolID.powercap, PowercapWire.cpcAttributes,
          [id, UInt32(limits.count)], atLeast: 1,
          "a powercap domain's concurrent power limits")
        let flags = answer[0]
        let count = Int(flags & 0xffff)
        let remaining = Int(flags >> 16)
        guard answer.count - 1 >= count * 12 else {
          throw .hardware(flags, "the platform's concurrent power limit answer is short")
        }
        if let left, count == 0 || remaining != left - count {
          throw .hardware(flags, "the platform's concurrent power limits do not add up")
        }
        for index in 0..<count {
          let start = 1 + index * 12
          let entry = Array(answer[start..<(start + 12)])
          guard entry[0] == UInt32(limits.count) else {
            throw .hardware(entry[0], "the platform's concurrent power limits are not sequential")
          }
          guard entry[1] & ~UInt32(1) == 0 else {
            throw .hardware(entry[1], "the platform's concurrent power limit flags are reserved")
          }
          guard entry[2] != 0, entry[3] != 0 else {
            throw .hardware(entry[2], "the platform's concurrent power limit has a zero cap bound")
          }
          try SCMIPlatform.checkedPowercapRange(
            entry[2], entry[3], entry[4], evidence: entry[0], "concurrent power cap bounds")
          try SCMIPlatform.checkedPowercapRange(
            entry[5], entry[6], entry[7], evidence: entry[0],
            "concurrent capping-interval bounds")
          limits.append(
            PowercapLimitWireDescription(
              identifier: entry[0], name: scmiName(entry[8..<12]), canSetCap: entry[1] & 1 != 0,
              minimumPowerCap: entry[2], maximumPowerCap: entry[3], powerCapStep: entry[4],
              minimumCai: entry[5], maximumCai: entry[6], caiStep: entry[7]))
        }
        if remaining == 0 { break }
        guard count > 0 else {
          throw .hardware(flags, "the platform's concurrent power limits never end")
        }
        left = remaining
      }
    } catch {
      if case .unsupported = error {
        throw .hardware(
          id, "the platform does not answer the concurrent power limits it describes")
      }
      throw error
    }
    guard limits.count == expectedCount else {
      throw .hardware(
        UInt32(limits.count), "the platform's concurrent power limit count does not add up")
    }
    // CPC orders the identifiers by decreasing capping intervals and the
    // ranges may not overlap. A zero endpoint is the protocol's absence of
    // evidence, so only complete ranges can prove either invariant.
    for index in 1..<limits.count {
      let longer = limits[index - 1]
      let shorter = limits[index]
      guard longer.minimumCai != 0, longer.maximumCai != 0,
        shorter.minimumCai != 0, shorter.maximumCai != 0
      else { continue }
      guard shorter.maximumCai < longer.minimumCai else {
        throw .hardware(
          shorter.identifier, "the platform's concurrent power limit intervals overlap")
      }
    }
    return limits
  }

  /// The domain's immutable evidence, asked for once. The unit bits are
  /// evidence only when they name a unit the wire defines; anything else
  /// is the platform's own scale, which orders nothing because caps of
  /// different domains never compare.
  mutating func powercapWireDescription(
    domain: Int
  ) throws(DriverError) -> PowercapDomainWireDescription {
    if let known = powercapDescriptions[domain] { return known }
    let id = try powercapResource(domain)
    guard let powercap else { throw .unsupported("the platform has no powercap domains") }
    let major = powercap.major
    let protocolID = SCMIProtocolID.powercap
    let answer = try channel.call(
      protocolID, PowercapWire.domainAttributes, [id], atLeast: major >= 3 ? 17 : 14,
      "a powercap domain")
    let attributes = answer[0]
    let powerScale: PerformancePowerScale
    switch attributes >> 23 & 3 {
    case 0: powerScale = .unitless
    case 1: powerScale = .microwatts
    case 2: powerScale = .milliwatts
    default:
      throw .hardware(attributes, "the platform's powercap power unit is reserved")
    }
    if major >= 3 {
      guard attributes & PowercapWire.lowReserved == 0 else {
        throw .hardware(attributes, "the platform's powercap attributes are reserved")
      }
    }
    let name = try name(
      protocolID, id, short: answer[1..<5],
      extended: attributes & PowercapWire.extendedName != 0, command: PowercapWire.nameGet)
    // Bounds that end before they start, or a nonzero grain outside them,
    // are malformed evidence rather than a ceiling nobody could keep.
    try SCMIPlatform.checkedPowercapRange(
      answer[5], answer[6], answer[7], evidence: attributes, "powercap measurement-interval bounds")
    try SCMIPlatform.checkedPowercapRange(
      answer[8], answer[9], answer[10], evidence: attributes, "powercap cap bounds")
    if major >= 3 {
      guard answer[8] != 0, answer[9] != 0 else {
        throw .hardware(attributes, "the platform's powercap cap bound is zero")
      }
    }

    let minimumCai: UInt32
    let maximumCai: UInt32
    let caiStep: UInt32
    let canSetCai: Bool
    if major >= 3 {
      try SCMIPlatform.checkedPowercapRange(
        answer[14], answer[15], answer[16], evidence: attributes,
        "powercap capping-interval bounds")
      minimumCai = answer[14]
      maximumCai = answer[15]
      caiStep = answer[16]
      canSetCai = attributes & PowercapWire.caiConfiguration != 0
    } else {
      // Version 2's PAI is both the measurement interval and the interval
      // the cap is enforced over.
      minimumCai = answer[5]
      maximumCai = answer[6]
      caiStep = answer[7]
      canSetCai = attributes & PowercapWire.maiConfiguration != 0
    }

    var limits = [
      PowercapLimitWireDescription(
        identifier: 0, name: nil, canSetCap: attributes & PowercapWire.capConfiguration != 0,
        minimumPowerCap: answer[8], maximumPowerCap: answer[9], powerCapStep: answer[10],
        minimumCai: minimumCai, maximumCai: maximumCai, caiStep: caiStep)
    ]
    if major >= 3 {
      let count = Int((attributes & PowercapWire.concurrentPowerLimits) >> 15)
      guard count > 0 else {
        throw .hardware(attributes, "the platform's powercap domain has no power limits")
      }
      if count > 1 {
        let described = try powercapConcurrentLimits(domain: id, count: count)
        // The domain attributes repeat CPL0's numeric bounds. They are two
        // reports of the same immutable evidence, so disagreement is not a
        // choice of interpretation.
        let first = described[0]
        guard first.minimumPowerCap == answer[8], first.maximumPowerCap == answer[9],
          first.powerCapStep == answer[10], first.minimumCai == answer[14],
          first.maximumCai == answer[15], first.caiStep == answer[16]
        else {
          throw .hardware(attributes, "the platform's first concurrent power limit disagrees")
        }
        limits = described
      }
    }

    let description = PowercapDomainWireDescription(
      name: name, powerScale: powerScale,
      canMeasure: attributes & PowercapWire.monitoring != 0,
      canSetMeasurementAveragingInterval: attributes & PowercapWire.maiConfiguration != 0,
      minimumMeasurementAveragingInterval: answer[5],
      maximumMeasurementAveragingInterval: answer[6],
      measurementAveragingIntervalStep: answer[7],
      canSetCappingAveragingInterval: canSetCai,
      asynchronousCapSet: attributes & PowercapWire.asynchronousCapSet != 0,
      limits: limits,
      sustainablePower: answer[11], accuracy: answer[12], parent: answer[13])
    powercapDescriptions[domain] = description
    return description
  }

  private func powercapLimit(
    _ wire: PowercapDomainWireDescription, _ limit: Int
  ) throws(DriverError) -> PowercapLimitWireDescription {
    guard limit >= 0, limit < wire.limits.count else {
      throw .invalidRequest("the powercap domain has no such power limit")
    }
    return wire.limits[limit]
  }

  mutating func describePowercap(domain: Int) throws(DriverError) -> PowercapDomainDescription {
    let wire = try powercapWireDescription(domain: domain)
    // A parent is another powercap domain of the same platform; one the
    // platform does not have is malformed evidence rather than no parent.
    let parent: Int?
    if wire.parent == PowercapWire.noParent {
      parent = nil
    } else if let powercap, Int(wire.parent) < powercap.count {
      parent = Int(wire.parent)
    } else {
      throw .hardware(wire.parent, "the platform's powercap parent is not a powercap domain")
    }
    return PowercapDomainDescription(
      name: wire.name, powerScale: wire.powerScale, canMeasure: wire.canMeasure,
      canSetMeasurementAveragingInterval: wire.canSetMeasurementAveragingInterval,
      minimumMeasurementAveragingIntervalMicroseconds: wire.minimumMeasurementAveragingInterval,
      maximumMeasurementAveragingIntervalMicroseconds: wire.maximumMeasurementAveragingInterval,
      measurementAveragingIntervalStepMicroseconds: wire.measurementAveragingIntervalStep,
      canSetCappingAveragingInterval: wire.canSetCappingAveragingInterval,
      limits: wire.limits.map {
        PowercapLimitDescription(
          identifier: Int($0.identifier), name: $0.name, canSetCap: $0.canSetCap,
          minimumPowerCap: $0.minimumPowerCap, maximumPowerCap: $0.maximumPowerCap,
          powerCapStep: $0.powerCapStep, minimumCaiMicroseconds: $0.minimumCai,
          maximumCaiMicroseconds: $0.maximumCai, caiStepMicroseconds: $0.caiStep)
      },
      sustainablePower: wire.sustainablePower == 0 ? nil : wire.sustainablePower,
      accuracy: wire.accuracy == 0 ? nil : wire.accuracy, parent: parent)
  }

  /// The ceiling one of the domain's power limits is kept inside now, in
  /// its power scale.
  mutating func powercapCap(domain: Int, limit: Int = 0) throws(DriverError) -> UInt32 {
    let id = try powercapResource(domain)
    let wire = try powercapWireDescription(domain: domain)
    _ = try powercapLimit(wire, limit)
    let parameters = powercap!.major >= 3 ? [id, UInt32(limit)] : [id]
    let answer = try channel.call(
      SCMIProtocolID.powercap, PowercapWire.capGet, parameters, atLeast: 1,
      "a powercap domain's cap")
    return answer[0]
  }

  /// Keeps one of the domain's power limits inside `cap`; the limit has
  /// that ceiling when this returns. A ceiling outside the bounds the
  /// platform described is refused before the platform is asked, except
  /// zero, which the protocol defines as disabling that power limit. A
  /// domain advertising the asynchronous form is changed through it when
  /// the agent-directed lane can carry its completion: the flags' bit one
  /// asks for the asynchronous form, the immediate answer is bare
  /// acceptance and the delayed response repeats the domain, cap and (in
  /// protocol version 3) CPL identifier. Without the lane the synchronous
  /// form remains the protocol's fallback rather than a completion being
  /// promised early.
  mutating func setPowercapCap(domain: Int, limit: Int = 0, cap: UInt32) throws(DriverError) {
    let id = try powercapResource(domain)
    let wire = try powercapWireDescription(domain: domain)
    let powerLimit = try powercapLimit(wire, limit)
    guard powerLimit.canSetCap else {
      throw .unsupported("the powercap limit's cap cannot be set")
    }
    guard cap == 0 || cap >= powerLimit.minimumPowerCap && cap <= powerLimit.maximumPowerCap else {
      throw .invalidRequest("the powercap limit's bounds do not hold that cap")
    }
    let version3 = powercap!.major >= 3
    let what = "setting a powercap domain's cap"
    let delayedPayloadWords = version3 ? 4 : 3
    if wire.asynchronousCapSet, let eventChannel = events,
      eventChannel.capacity >= delayedPayloadWords
    {
      let parameters =
        version3
        ? [id, UInt32(limit), PowercapWire.asynchronousSet, cap]
        : [id, PowercapWire.asynchronousSet, cap]
      let completion = try callWithDelayedResponse(
        SCMIProtocolID.powercap, PowercapWire.capSet, parameters,
        atLeast: delayedPayloadWords - 1, what)
      if version3 {
        guard completion.count == 3, completion[0] == id, completion[2] == UInt32(limit) else {
          throw .hardware(
            completion.first ?? UInt32(completion.count),
            "the platform's delayed powercap completion names another domain or limit")
        }
      } else {
        guard completion.count == 2, completion[0] == id else {
          throw .hardware(
            completion.first ?? UInt32(completion.count),
            "the platform's delayed powercap completion names another domain")
        }
      }
      return
    }
    let parameters = version3 ? [id, UInt32(limit), 0, cap] : [id, 0, cap]
    _ = try channel.call(SCMIProtocolID.powercap, PowercapWire.capSet, parameters, what)
  }

  /// The interval the domain averages power measurements over, in
  /// microseconds.
  mutating func powercapMeasurementAveragingInterval(domain: Int) throws(DriverError) -> UInt32 {
    let id = try powercapResource(domain)
    _ = try powercapWireDescription(domain: domain)
    let answer = try channel.call(
      SCMIProtocolID.powercap, PowercapWire.maiGet, [id], atLeast: 1,
      "a powercap domain's measurement averaging interval")
    return answer[0]
  }

  mutating func setPowercapMeasurementAveragingInterval(
    domain: Int, microseconds: UInt32
  ) throws(DriverError) {
    let id = try powercapResource(domain)
    let wire = try powercapWireDescription(domain: domain)
    guard wire.canSetMeasurementAveragingInterval else {
      throw .unsupported("the powercap domain's measurement averaging interval cannot be set")
    }
    guard microseconds != 0, microseconds >= wire.minimumMeasurementAveragingInterval,
      microseconds <= wire.maximumMeasurementAveragingInterval
    else {
      throw .invalidRequest("the powercap domain's bounds do not hold that interval")
    }
    _ = try channel.call(
      SCMIProtocolID.powercap, PowercapWire.maiSet, [id, 0, microseconds],
      "setting a powercap domain's measurement averaging interval")
  }

  /// The interval one of the domain's power limits is enforced over, in
  /// microseconds. On version 2 this is the same PAI the measurement
  /// operations use.
  mutating func powercapCappingAveragingInterval(
    domain: Int, limit: Int = 0
  ) throws(DriverError) -> UInt32 {
    let id = try powercapResource(domain)
    let wire = try powercapWireDescription(domain: domain)
    _ = try powercapLimit(wire, limit)
    if powercap!.major < 3 {
      let answer = try channel.call(
        SCMIProtocolID.powercap, PowercapWire.maiGet, [id], atLeast: 1,
        "a powercap domain's averaging interval")
      return answer[0]
    }
    let answer = try channel.call(
      SCMIProtocolID.powercap, PowercapWire.caiGet, [id, UInt32(limit)], atLeast: 1,
      "a powercap limit's capping averaging interval")
    return answer[0]
  }

  mutating func setPowercapCappingAveragingInterval(
    domain: Int, limit: Int = 0, microseconds: UInt32
  ) throws(DriverError) {
    let id = try powercapResource(domain)
    let wire = try powercapWireDescription(domain: domain)
    let powerLimit = try powercapLimit(wire, limit)
    guard wire.canSetCappingAveragingInterval else {
      throw .unsupported("the powercap domain's capping averaging interval cannot be set")
    }
    guard microseconds != 0, microseconds >= powerLimit.minimumCai,
      microseconds <= powerLimit.maximumCai
    else {
      throw .invalidRequest("the powercap limit's bounds do not hold that interval")
    }
    let parameters =
      powercap!.major >= 3 ? [id, 0, microseconds, UInt32(limit)] : [id, 0, microseconds]
    _ = try channel.call(
      SCMIProtocolID.powercap,
      powercap!.major >= 3 ? PowercapWire.caiSet : PowercapWire.maiSet, parameters,
      "setting a powercap limit's capping averaging interval")
  }

  /// The domain's measured draw and the measurement interval it was
  /// averaged over. A domain the platform does not measure is
  /// `unsupported` before the platform is asked, because its answer would
  /// be noise.
  mutating func powercapMeasurements(domain: Int) throws(DriverError) -> PowercapMeasurements {
    let id = try powercapResource(domain)
    let wire = try powercapWireDescription(domain: domain)
    guard wire.canMeasure else {
      throw .unsupported("the powercap domain does not measure its draw")
    }
    let answer = try channel.call(
      SCMIProtocolID.powercap, PowercapWire.measurementsGet, [id], atLeast: 2,
      "a powercap domain's measurements")
    return PowercapMeasurements(power: answer[0], averagingIntervalMicroseconds: answer[1])
  }
}
