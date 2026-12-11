// The SCMI powercap protocol behind the channel (Arm DEN 0056): the power
// ceilings the platform keeps its powercap domains inside, in the power
// unit the domain's attributes publish. Only the synchronous commands are
// used. An asynchronous cap change (the attributes' asynchronous bit) is
// never requested because this channel carries no delayed answers, the
// fastchannel bits remain discovery evidence for the same reason, and the
// change notifications need the platform's own channel to the agent.

import PlatformServices
import TarwinDeviceKit

/// What one powercap domain is, asked once and kept: the exact bounds the
/// platform answers for, in the controller's power scale.
public struct PowercapDomainDescription: Equatable, Sendable {
  public let name: String
  /// The unit the cap, step, accuracy and measurement values are in.
  public let powerScale: PerformancePowerScale
  /// Whether the cap can be set at all. A domain without the capability
  /// is read-only evidence.
  public let canSetCap: Bool
  /// Whether the domain measures its power draw.
  public let canMeasure: Bool
  /// Whether the power averaging interval can be set.
  public let canSetPai: Bool
  /// The averaging-interval bounds in microseconds; `step` is the grain
  /// between them. Zero bounds are no evidence either way.
  public let minimumPaiMicroseconds: UInt32
  public let maximumPaiMicroseconds: UInt32
  public let paiStepMicroseconds: UInt32
  /// The cap bounds in the power scale, and the grain between them.
  public let minimumPowerCap: UInt32
  public let maximumPowerCap: UInt32
  public let powerCapStep: UInt32
  /// The power the domain sustains indefinitely, where the platform says
  /// one; zero is no evidence.
  public let sustainablePower: UInt32?
  /// The measurement accuracy in the power scale, where nonzero.
  public let accuracy: UInt32?
  /// The parent domain this one's draw is accounted inside, when the
  /// platform names one.
  public let parent: Int?
}

/// What measuring a powercap domain gave: the draw and the averaging
/// interval it was taken over, both in the domain's wire units.
public struct PowercapMeasurements: Equatable, Sendable {
  public let power: UInt32
  public let paiMicroseconds: UInt32
}

extension SCMIPlatform {
  enum PowercapWire {
    static let domainAttributes: UInt8 = 0x3
    static let capGet: UInt8 = 0x4
    static let capSet: UInt8 = 0x5
    static let paiGet: UInt8 = 0x6
    static let paiSet: UInt8 = 0x7
    static let nameGet: UInt8 = 0x8
    static let measurementsGet: UInt8 = 0x9
    static let capConfiguration: UInt32 = 1 << 27
    static let monitoring: UInt32 = 1 << 26
    static let paiConfiguration: UInt32 = 1 << 25
    static let extendedName: UInt32 = 1 << 28
    static let noParent: UInt32 = 0xffff_ffff
  }
}

/// The immutable wire evidence of one powercap domain.
struct PowercapDomainWireDescription: Equatable, Sendable {
  var name: String
  var powerScale: PerformancePowerScale
  var canSetCap: Bool
  var canMeasure: Bool
  var canSetPai: Bool
  var minimumPai: UInt32
  var maximumPai: UInt32
  var paiStep: UInt32
  var minimumPowerCap: UInt32
  var maximumPowerCap: UInt32
  var powerCapStep: UInt32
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

  /// The domain's immutable evidence, asked for once. The unit bits are
  /// evidence only when they name a unit the wire defines; anything else
  /// is the platform's own scale, which orders nothing because caps of
  /// different domains never compare.
  mutating func powercapWireDescription(
    domain: Int
  ) throws(DriverError) -> PowercapDomainWireDescription {
    if let known = powercapDescriptions[domain] { return known }
    let id = try powercapResource(domain)
    let protocolID = SCMIProtocolID.powercap
    let answer = try channel.call(
      protocolID, PowercapWire.domainAttributes, [id], atLeast: 14, "a powercap domain")
    let attributes = answer[0]
    let powerScale: PerformancePowerScale
    switch attributes >> 23 & 3 {
    case 1: powerScale = .microwatts
    case 2: powerScale = .milliwatts
    default: powerScale = .unitless
    }
    let name = try name(
      protocolID, id, short: answer[1..<5],
      extended: attributes & PowercapWire.extendedName != 0, command: PowercapWire.nameGet)
    // Bounds that end before they start, or a nonzero grain outside them,
    // are malformed evidence rather than a ceiling nobody could keep.
    guard answer[5] <= answer[6], answer[8] <= answer[9] else {
      throw .hardware(attributes, "the platform's powercap bounds end before they start")
    }
    let description = PowercapDomainWireDescription(
      name: name, powerScale: powerScale,
      canSetCap: attributes & PowercapWire.capConfiguration != 0,
      canMeasure: attributes & PowercapWire.monitoring != 0,
      canSetPai: attributes & PowercapWire.paiConfiguration != 0,
      minimumPai: answer[5], maximumPai: answer[6], paiStep: answer[7],
      minimumPowerCap: answer[8], maximumPowerCap: answer[9], powerCapStep: answer[10],
      sustainablePower: answer[11], accuracy: answer[12], parent: answer[13])
    powercapDescriptions[domain] = description
    return description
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
      name: wire.name, powerScale: wire.powerScale, canSetCap: wire.canSetCap,
      canMeasure: wire.canMeasure, canSetPai: wire.canSetPai,
      minimumPaiMicroseconds: wire.minimumPai, maximumPaiMicroseconds: wire.maximumPai,
      paiStepMicroseconds: wire.paiStep,
      minimumPowerCap: wire.minimumPowerCap, maximumPowerCap: wire.maximumPowerCap,
      powerCapStep: wire.powerCapStep,
      sustainablePower: wire.sustainablePower == 0 ? nil : wire.sustainablePower,
      accuracy: wire.accuracy == 0 ? nil : wire.accuracy, parent: parent)
  }

  /// The ceiling the domain is kept inside now, in its power scale.
  mutating func powercapCap(domain: Int) throws(DriverError) -> UInt32 {
    let id = try powercapResource(domain)
    _ = try powercapWireDescription(domain: domain)
    let answer = try channel.call(
      SCMIProtocolID.powercap, PowercapWire.capGet, [id], atLeast: 1, "a powercap domain's cap")
    return answer[0]
  }

  /// Keeps the domain inside `cap`. A ceiling outside the bounds the
  /// platform described is refused before the platform is asked; the
  /// synchronous form is the only one this channel can run.
  mutating func setPowercapCap(domain: Int, cap: UInt32) throws(DriverError) {
    let id = try powercapResource(domain)
    let wire = try powercapWireDescription(domain: domain)
    guard wire.canSetCap else {
      throw .unsupported("the powercap domain's cap cannot be set")
    }
    guard cap >= wire.minimumPowerCap, cap <= wire.maximumPowerCap else {
      throw .invalidRequest("the powercap domain's bounds do not hold that cap")
    }
    _ = try channel.call(
      SCMIProtocolID.powercap, PowercapWire.capSet, [id, 0, cap],
      "setting a powercap domain's cap")
  }

  /// The averaging interval the domain measures and enforces over, in
  /// microseconds.
  mutating func powercapPai(domain: Int) throws(DriverError) -> UInt32 {
    let id = try powercapResource(domain)
    _ = try powercapWireDescription(domain: domain)
    let answer = try channel.call(
      SCMIProtocolID.powercap, PowercapWire.paiGet, [id], atLeast: 1,
      "a powercap domain's averaging interval")
    return answer[0]
  }

  mutating func setPowercapPai(domain: Int, microseconds: UInt32) throws(DriverError) {
    let id = try powercapResource(domain)
    let wire = try powercapWireDescription(domain: domain)
    guard wire.canSetPai else {
      throw .unsupported("the powercap domain's averaging interval cannot be set")
    }
    guard microseconds >= wire.minimumPai, microseconds <= wire.maximumPai else {
      throw .invalidRequest("the powercap domain's bounds do not hold that interval")
    }
    _ = try channel.call(
      SCMIProtocolID.powercap, PowercapWire.paiSet, [id, 0, microseconds],
      "setting a powercap domain's averaging interval")
  }

  /// The domain's measured draw and the interval it was averaged over.
  /// A domain the platform does not measure is `unsupported` before the
  /// platform is asked, because its answer would be noise.
  mutating func powercapMeasurements(domain: Int) throws(DriverError) -> PowercapMeasurements {
    let id = try powercapResource(domain)
    let wire = try powercapWireDescription(domain: domain)
    guard wire.canMeasure else {
      throw .unsupported("the powercap domain does not measure its draw")
    }
    let answer = try channel.call(
      SCMIProtocolID.powercap, PowercapWire.measurementsGet, [id], atLeast: 2,
      "a powercap domain's measurements")
    return PowercapMeasurements(power: answer[0], paiMicroseconds: answer[1])
  }
}
