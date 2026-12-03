// The platform behind a channel: what it says it is, the protocols it
// implements, and the commands of the four protocols the power plane's
// families are made of (clock, voltage, reset and power domain). Every
// operation on a resource is a fixed number of commands whatever the
// number of resources; what a resource is (its name, its rates or levels)
// is asked for once, when somebody first wants it, and kept.

import PlatformServices
import TarwinDeviceKit

/// The protocols' numbers.
public enum SCMIProtocolID {
  public static let base: UInt8 = 0x10
  public static let powerDomain: UInt8 = 0x11
  public static let clock: UInt8 = 0x14
  public static let reset: UInt8 = 0x16
  public static let voltage: UInt8 = 0x17
}

/// What the platform says it is.
public struct SCMIIdentity: Equatable, Sendable {
  public let vendor: String
  public let subVendor: String
  public let implementationVersion: UInt32
  /// The protocols it implements besides the base protocol, lowest first.
  public let protocols: [UInt8]
}

struct SCMIPlatform: Sendable {
  /// The commands every protocol has.
  enum Common {
    static let version: UInt8 = 0x0
    static let attributes: UInt8 = 0x1
  }
  enum Base {
    static let vendor: UInt8 = 0x3
    static let subVendor: UInt8 = 0x4
    static let implementationVersion: UInt8 = 0x5
    static let listProtocols: UInt8 = 0x6
  }
  enum Power {
    static let attributes: UInt8 = 0x3
    static let stateSet: UInt8 = 0x4
    static let stateGet: UInt8 = 0x5
    static let nameGet: UInt8 = 0x8
    static let extendedName: UInt32 = 1 << 27
    static let off: UInt32 = 1 << 30
    static let lost: UInt32 = 1 << 30
    static let identifier: UInt32 = 0x0fff_ffff
  }
  enum Clock {
    static let attributes: UInt8 = 0x3
    static let describeRates: UInt8 = 0x4
    static let rateSet: UInt8 = 0x5
    static let rateGet: UInt8 = 0x6
    static let configSet: UInt8 = 0x7
    static let nameGet: UInt8 = 0x8
    static let enabled: UInt32 = 1 << 0
    static let extendedName: UInt32 = 1 << 29
  }
  enum Reset {
    static let attributes: UInt8 = 0x3
    static let reset: UInt8 = 0x4
    static let nameGet: UInt8 = 0x6
    static let extendedName: UInt32 = 1 << 29
    static let autonomous: UInt32 = 1 << 0
    static let assert: UInt32 = 1 << 1
    static let noLatency: UInt32 = 0xffff_ffff
  }
  enum Voltage {
    static let attributes: UInt8 = 0x3
    static let describeLevels: UInt8 = 0x4
    static let configSet: UInt8 = 0x5
    static let configGet: UInt8 = 0x6
    static let levelSet: UInt8 = 0x7
    static let levelGet: UInt8 = 0x8
    static let nameGet: UInt8 = 0x9
    static let extendedName: UInt32 = 1 << 30
    static let mode: UInt32 = 0xf
    static let on: UInt32 = 0x7
    static let off: UInt32 = 0x0
  }
  /// A list that comes in pieces (rates, levels): how many values this
  /// piece has, whether they are a range, and how many are left.
  enum Pieces {
    static func count(_ flags: UInt32) -> Int { Int(flags & 0xfff) }
    static func isRange(_ flags: UInt32) -> Bool { flags & 1 << 12 != 0 }
    static func remaining(_ flags: UInt32) -> Int { Int(flags >> 16) }
  }

  /// One protocol the platform implements, with how many resources it has.
  struct Family: Sendable {
    let major: UInt16
    let count: Int
  }

  var channel: SCMIChannel
  let identity: SCMIIdentity
  let baseVersion: UInt32
  let clocks: Family?
  let regulators: Family?
  let resets: Family?
  let domains: Family?
  /// Protocols the platform lists and then would not describe.
  let unusable: [UInt8]
  private var clockDescriptions: [Int: ClockDescription] = [:]
  private var regulatorDescriptions: [Int: RegulatorDescription] = [:]
  private var resetDescriptions: [Int: ResetDescription] = [:]
  private var domainDescriptions: [Int: PowerDomainDescription] = [:]

  /// Asks the platform what it is. A platform whose base protocol is not
  /// one this driver knows is `unsupported`.
  init(channel: SCMIChannel) throws(DriverError) {
    var channel = channel
    let base = SCMIProtocolID.base
    baseVersion = try channel.call(base, Common.version, atLeast: 1, "the base protocol")[0]
    guard (1...2).contains(baseVersion >> 16) else {
      throw .unsupported("SCMI base protocol version \(baseVersion >> 16).\(baseVersion & 0xffff)")
    }
    let attributes = try channel.call(base, Common.attributes, atLeast: 1, "the base protocol")[0]
    let listed = Int(attributes & 0xff)
    let vendor = scmiName(
      try channel.call(base, Base.vendor, atLeast: 1, "the vendor's name").prefix(4))
    // A platform need not have a sub-vendor or tell its version; one that
    // is not there is another matter.
    func optional(_ message: UInt8) throws(DriverError) -> [UInt32]? {
      do throws(DriverError) {
        return try channel.call(base, message, atLeast: 1, "an optional answer")
      } catch {
        if error == .deviceRemoved || error == .deviceNotResponding { throw error }
        return nil
      }
    }
    let subVendor = try optional(Base.subVendor).map { scmiName($0.prefix(4)) } ?? ""
    let implementation = try optional(Base.implementationVersion)?[0] ?? 0

    var protocols: [UInt8] = []
    while protocols.count < listed {
      let answer = try channel.call(
        base, Base.listProtocols, [UInt32(protocols.count)], atLeast: 1, "the list of protocols")
      let count = Int(answer[0])
      // Each answer has to bring the list forward, and to hold what it
      // says it holds.
      guard count > 0, count <= listed - protocols.count, answer.count - 1 >= (count + 3) / 4
      else { throw .hardware(answer[0], "the platform's list of protocols does not add up") }
      for index in 0..<count {
        protocols.append(
          UInt8(truncatingIfNeeded: answer[1 + index / 4] >> UInt32(8 * (index % 4))))
      }
    }
    protocols = Array(Set(protocols)).sorted()
    identity = SCMIIdentity(
      vendor: vendor, subVendor: subVendor, implementationVersion: implementation,
      protocols: protocols)

    var unusable: [UInt8] = []
    func family(_ id: UInt8) throws(DriverError) -> Family? {
      guard protocols.contains(id) else { return nil }
      do throws(DriverError) {
        let version = try channel.call(id, Common.version, atLeast: 1, "a protocol's version")[0]
        let attributes = try channel.call(
          id, Common.attributes, atLeast: 1, "a protocol's attributes")[0]
        return Family(major: UInt16(version >> 16), count: Int(attributes & 0xffff))
      } catch {
        // A platform that is not there fails the start; one that only will
        // not describe a protocol goes without it.
        if error == .deviceRemoved || error == .deviceNotResponding { throw error }
        unusable.append(id)
        return nil
      }
    }
    clocks = try family(SCMIProtocolID.clock)
    regulators = try family(SCMIProtocolID.voltage)
    resets = try family(SCMIProtocolID.reset)
    domains = try family(SCMIProtocolID.powerDomain)
    self.unusable = unusable
    self.channel = channel
  }

  /// The family's resource `index`, as the platform numbers it.
  private func resource(_ family: Family?, _ index: Int, _ kind: String) throws(DriverError)
    -> UInt32
  {
    guard let family else { throw .unsupported("the platform has no " + kind + "s") }
    guard index >= 0, index < family.count else {
      throw .invalidRequest("the platform has no such " + kind)
    }
    return UInt32(index)
  }

  /// A resource's name: the long one when the platform says there is one
  /// and gives it, the sixteen characters of its attributes otherwise.
  private mutating func name(
    _ protocolID: UInt8, _ id: UInt32, short: ArraySlice<UInt32>, extended: Bool, command: UInt8
  ) throws(DriverError) -> String {
    if extended {
      do throws(DriverError) {
        let answer = try channel.call(protocolID, command, [id], atLeast: 2, "a name")
        let long = scmiName(answer.dropFirst().prefix(16))
        if !long.isEmpty { return long }
      } catch {
        if error == .deviceRemoved || error == .deviceNotResponding { throw error }
      }
    }
    return scmiName(short)
  }

  /// A list the platform gives in pieces: every value of every piece, and
  /// whether they are the three of a range. `width` is how many 32-bit
  /// values one entry takes.
  private mutating func pieces(
    _ protocolID: UInt8, _ command: UInt8, _ id: UInt32, width: Int, _ what: String
  ) throws(DriverError) -> (entries: [ArraySlice<UInt32>], isRange: Bool) {
    var entries: [ArraySlice<UInt32>] = []
    var isRange = false
    // How many entries the platform said were left after the last piece.
    var left: Int?
    while true {
      let answer = try channel.call(
        protocolID, command, [id, UInt32(entries.count)], atLeast: 1, what)
      let flags = answer[0]
      let count = Pieces.count(flags)
      let remaining = Pieces.remaining(flags)
      guard answer.count - 1 >= count * width else {
        throw .hardware(flags, "the platform's answer to " + what + " is short")
      }
      // Each piece has to bring the list forward by what it holds, so the
      // list ends.
      if let left, count == 0 || remaining != left - count {
        throw .hardware(flags, "the platform's " + what + " do not add up")
      }
      if entries.isEmpty { isRange = Pieces.isRange(flags) }
      for index in 0..<count {
        entries.append(answer[(1 + index * width)..<(1 + (index + 1) * width)])
      }
      if remaining == 0 || isRange { break }
      guard count > 0 else { throw .hardware(flags, "the platform's " + what + " never end") }
      left = remaining
    }
    if isRange, entries.count != 3 {
      throw .hardware(UInt32(entries.count), "the platform's " + what + " are not a range")
    }
    return (entries, isRange)
  }

  // MARK: Clocks

  mutating func describe(clock: Int) throws(DriverError) -> ClockDescription {
    let id = try resource(clocks, clock, "clock")
    if let known = clockDescriptions[clock] { return known }
    let protocolID = SCMIProtocolID.clock
    let answer = try channel.call(protocolID, Clock.attributes, [id], atLeast: 5, "a clock")
    let name = try name(
      protocolID, id, short: answer[1..<5],
      extended: answer[0] & Clock.extendedName != 0 && clocks!.major >= 2, command: Clock.nameGet)
    let (entries, isRange) = try pieces(
      protocolID, Clock.describeRates, id, width: 2, "a clock's rates")
    let values = entries.map { UInt64($0[$0.startIndex]) | UInt64($0[$0.startIndex + 1]) << 32 }
    let rates: ClockRates
    if isRange {
      guard values[0] <= values[1] else {
        throw .hardware(0, "the platform's range of rates ends before it starts")
      }
      rates = .range(lowest: values[0], highest: values[1], step: values[2])
    } else {
      rates = .discrete(Array(Set(values)).sorted())
    }
    let description = ClockDescription(name: name, rates: rates)
    clockDescriptions[clock] = description
    return description
  }

  mutating func isEnabled(clock: Int) throws(DriverError) -> Bool {
    let id = try resource(clocks, clock, "clock")
    let answer = try channel.call(
      SCMIProtocolID.clock, Clock.attributes, [id], atLeast: 1, "a clock")
    return answer[0] & Clock.enabled != 0
  }

  mutating func setEnabled(clock: Int, _ enabled: Bool) throws(DriverError) {
    let id = try resource(clocks, clock, "clock")
    // From version 3 the command also carries a vendor's setting, which
    // is left alone.
    let parameters: [UInt32] =
      clocks!.major >= 3 ? [id, enabled ? 1 : 0, 0] : [id, enabled ? 1 : 0]
    _ = try channel.call(
      SCMIProtocolID.clock, Clock.configSet, parameters,
      enabled ? "enabling a clock" : "disabling a clock")
  }

  mutating func rate(clock: Int) throws(DriverError) -> UInt64 {
    let id = try resource(clocks, clock, "clock")
    let answer = try channel.call(
      SCMIProtocolID.clock, Clock.rateGet, [id], atLeast: 2, "a clock's rate")
    return UInt64(answer[0]) | UInt64(answer[1]) << 32
  }

  mutating func setRate(
    clock: Int, hertz: UInt64, rounding: ClockRounding
  ) throws(DriverError) -> UInt64 {
    let id = try resource(clocks, clock, "clock")
    let round: UInt32
    switch rounding {
    case .down: round = 0
    case .up: round = 1
    case .closest: round = 2
    }
    _ = try channel.call(
      SCMIProtocolID.clock, Clock.rateSet,
      [round << 2, id, UInt32(truncatingIfNeeded: hertz), UInt32(truncatingIfNeeded: hertz >> 32)],
      "setting a clock's rate")
    return try rate(clock: clock)
  }

  // MARK: Regulators

  mutating func describe(regulator: Int) throws(DriverError) -> RegulatorDescription {
    let id = try resource(regulators, regulator, "regulator")
    if let known = regulatorDescriptions[regulator] { return known }
    let protocolID = SCMIProtocolID.voltage
    let answer = try channel.call(protocolID, Voltage.attributes, [id], atLeast: 5, "a regulator")
    let name = try name(
      protocolID, id, short: answer[1..<5],
      extended: answer[0] & Voltage.extendedName != 0 && regulators!.major >= 2,
      command: Voltage.nameGet)
    let (entries, isRange) = try pieces(
      protocolID, Voltage.describeLevels, id, width: 1, "a regulator's levels")
    let values = entries.map { Int64(Int32(bitPattern: $0[$0.startIndex])) }
    let levels: RegulatorLevels
    if isRange {
      guard values[0] <= values[1], values[2] >= 0 else {
        throw .hardware(0, "the platform's range of levels ends before it starts")
      }
      levels = .range(lowest: values[0], highest: values[1], step: values[2])
    } else {
      levels = .discrete(Array(Set(values)).sorted())
    }
    let description = RegulatorDescription(name: name, levels: levels)
    regulatorDescriptions[regulator] = description
    return description
  }

  mutating func isEnabled(regulator: Int) throws(DriverError) -> Bool {
    let id = try resource(regulators, regulator, "regulator")
    let answer = try channel.call(
      SCMIProtocolID.voltage, Voltage.configGet, [id], atLeast: 1, "a regulator's state")
    // Anything but off supplies, a vendor's modes included.
    return answer[0] & Voltage.mode != Voltage.off
  }

  mutating func setEnabled(regulator: Int, _ enabled: Bool) throws(DriverError) {
    let id = try resource(regulators, regulator, "regulator")
    _ = try channel.call(
      SCMIProtocolID.voltage, Voltage.configSet, [id, enabled ? Voltage.on : Voltage.off],
      enabled ? "enabling a regulator" : "disabling a regulator")
  }

  mutating func voltage(regulator: Int) throws(DriverError) -> Int64 {
    let id = try resource(regulators, regulator, "regulator")
    let answer = try channel.call(
      SCMIProtocolID.voltage, Voltage.levelGet, [id], atLeast: 1, "a regulator's level")
    return Int64(Int32(bitPattern: answer[0]))
  }

  mutating func setVoltage(regulator: Int, microvolts: Int64) throws(DriverError) {
    let id = try resource(regulators, regulator, "regulator")
    guard let level = Int32(exactly: microvolts) else {
      throw .invalidRequest("no regulator of the platform reaches that level")
    }
    _ = try channel.call(
      SCMIProtocolID.voltage, Voltage.levelSet, [id, 0, UInt32(bitPattern: level)],
      "setting a regulator's level")
  }

  // MARK: Resets

  mutating func describe(reset: Int) throws(DriverError) -> ResetDescription {
    let id = try resource(resets, reset, "reset")
    if let known = resetDescriptions[reset] { return known }
    let protocolID = SCMIProtocolID.reset
    let answer = try channel.call(protocolID, Reset.attributes, [id], atLeast: 6, "a reset")
    let name = try name(
      protocolID, id, short: answer[2..<6],
      extended: answer[0] & Reset.extendedName != 0 && resets!.major >= 3, command: Reset.nameGet)
    let description = ResetDescription(
      name: name, latencyMicroseconds: answer[1] == Reset.noLatency ? nil : answer[1])
    resetDescriptions[reset] = description
    return description
  }

  mutating func setAsserted(reset: Int, _ asserted: Bool) throws(DriverError) {
    let id = try resource(resets, reset, "reset")
    _ = try channel.call(
      SCMIProtocolID.reset, Reset.reset, [id, asserted ? Reset.assert : 0, 0],
      asserted ? "asserting a reset" : "letting a reset go")
  }

  mutating func pulse(reset: Int) throws(DriverError) {
    let id = try resource(resets, reset, "reset")
    _ = try channel.call(
      SCMIProtocolID.reset, Reset.reset, [id, Reset.autonomous, 0], "a reset")
  }

  // MARK: Power domains

  mutating func describe(domain: Int) throws(DriverError) -> PowerDomainDescription {
    let id = try resource(domains, domain, "power domain")
    if let known = domainDescriptions[domain] { return known }
    let protocolID = SCMIProtocolID.powerDomain
    let answer = try channel.call(protocolID, Power.attributes, [id], atLeast: 5, "a power domain")
    let name = try name(
      protocolID, id, short: answer[1..<5],
      extended: answer[0] & Power.extendedName != 0 && domains!.major >= 3, command: Power.nameGet)
    let description = PowerDomainDescription(name: name)
    domainDescriptions[domain] = description
    return description
  }

  mutating func state(domain: Int) throws(DriverError) -> PowerDomainState {
    let id = try resource(domains, domain, "power domain")
    let state = try channel.call(
      SCMIProtocolID.powerDomain, Power.stateGet, [id], atLeast: 1, "a power domain's state")[0]
    switch state {
    case 0: return .on
    case Power.off: return .off
    default:
      return .other(identifier: state & Power.identifier, retains: state & Power.lost == 0)
    }
  }

  mutating func setOn(domain: Int, _ on: Bool) throws(DriverError) {
    let id = try resource(domains, domain, "power domain")
    // Flags zero: the platform answers when the domain is in the state.
    _ = try channel.call(
      SCMIProtocolID.powerDomain, Power.stateSet, [0, id, on ? 0 : Power.off],
      on ? "turning a power domain on" : "turning a power domain off")
  }
}
