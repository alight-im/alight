// USB Power Delivery objects (USB PD 3.1 section 6.4): what a source offers
// and what a sink asked for.

/// One offer of a source's capabilities.
public enum PowerDataObject: Equatable, Sendable {
  case fixed(millivolts: UInt32, milliamperes: UInt32, flags: FixedSupplyFlags)
  case battery(minimumMillivolts: UInt32, maximumMillivolts: UInt32, milliwatts: UInt32)
  case variable(minimumMillivolts: UInt32, maximumMillivolts: UInt32, milliamperes: UInt32)
  /// A programmable supply: any voltage in the range, in 20 mV steps.
  case programmable(minimumMillivolts: UInt32, maximumMillivolts: UInt32, milliamperes: UInt32)
  /// An adjustable supply of the extended power range.
  case adjustable(minimumMillivolts: UInt32, maximumMillivolts: UInt32, milliwatts: UInt32)
  /// An object this driver does not know.
  case other(UInt32)

  public struct FixedSupplyFlags: OptionSet, Equatable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let dualRolePower = FixedSupplyFlags(rawValue: 1 << 0)
    /// The source is not a battery about to run out.
    public static let unconstrainedPower = FixedSupplyFlags(rawValue: 1 << 1)
    public static let usbCommunication = FixedSupplyFlags(rawValue: 1 << 2)
    public static let dualRoleData = FixedSupplyFlags(rawValue: 1 << 3)
  }

  public init(_ raw: UInt32) {
    func field(_ low: UInt32, _ bits: UInt32) -> UInt32 { (raw >> low) & ((1 << bits) - 1) }
    switch raw >> 30 {
    case 0:
      var flags = FixedSupplyFlags()
      if field(29, 1) != 0 { flags.insert(.dualRolePower) }
      if field(27, 1) != 0 { flags.insert(.unconstrainedPower) }
      if field(26, 1) != 0 { flags.insert(.usbCommunication) }
      if field(25, 1) != 0 { flags.insert(.dualRoleData) }
      self = .fixed(millivolts: field(10, 10) * 50, milliamperes: field(0, 10) * 10, flags: flags)
    case 1:
      self = .battery(
        minimumMillivolts: field(10, 10) * 50, maximumMillivolts: field(20, 10) * 50,
        milliwatts: field(0, 10) * 250)
    case 2:
      self = .variable(
        minimumMillivolts: field(10, 10) * 50, maximumMillivolts: field(20, 10) * 50,
        milliamperes: field(0, 10) * 10)
    default:
      switch field(28, 2) {
      case 0:
        self = .programmable(
          minimumMillivolts: field(8, 8) * 100, maximumMillivolts: field(17, 8) * 100,
          milliamperes: field(0, 7) * 50)
      case 1:
        self = .adjustable(
          minimumMillivolts: field(8, 8) * 100, maximumMillivolts: field(17, 9) * 100,
          milliwatts: field(0, 8) * 1000)
      default: self = .other(raw)
      }
    }
  }

  /// The most the offer can deliver.
  public var maximumMilliwatts: UInt32 {
    func power(_ millivolts: UInt32, _ milliamperes: UInt32) -> UInt32 {
      UInt32(clamping: UInt64(millivolts) * UInt64(milliamperes) / 1000)
    }
    switch self {
    case .fixed(let millivolts, let milliamperes, _): return power(millivolts, milliamperes)
    case .battery(_, _, let milliwatts), .adjustable(_, _, let milliwatts): return milliwatts
    case .variable(_, let millivolts, let milliamperes),
      .programmable(_, let millivolts, let milliamperes):
      return power(millivolts, milliamperes)
    case .other: return 0
    }
  }
}

/// The agreement a request made of `offers`: the offer it names and the
/// operating point it asked for. Nil when the request names no offer, or
/// one this driver cannot read.
public func powerContract(request raw: UInt32, offers: [PowerDataObject]) -> PowerContract? {
  let position = Int(raw >> 28)
  guard position >= 1, position <= offers.count else { return nil }
  func field(_ low: UInt32, _ bits: UInt32) -> UInt32 { (raw >> low) & ((1 << bits) - 1) }
  let mismatch = field(26, 1) != 0
  switch offers[position - 1] {
  case .fixed(let millivolts, _, _):
    return PowerContract(
      millivolts: millivolts, milliamperes: field(10, 10) * 10, mismatch: mismatch)
  case .variable(_, let millivolts, _):
    return PowerContract(
      millivolts: millivolts, milliamperes: field(10, 10) * 10, mismatch: mismatch)
  case .battery(_, let millivolts, _):
    // A battery request is in power; the current is what that power is at
    // the offer's highest voltage.
    guard millivolts != 0 else { return nil }
    let milliwatts = UInt64(field(10, 10)) * 250
    return PowerContract(
      millivolts: millivolts, milliamperes: UInt32(milliwatts * 1000 / UInt64(millivolts)),
      mismatch: mismatch)
  case .programmable(let low, let high, _):
    let millivolts = field(9, 11) * 20
    guard millivolts >= low, millivolts <= high else { return nil }
    return PowerContract(
      millivolts: millivolts, milliamperes: field(0, 7) * 50, mismatch: mismatch)
  case .adjustable(let low, let high, _):
    let millivolts = field(9, 12) * 25
    guard millivolts >= low, millivolts <= high else { return nil }
    return PowerContract(
      millivolts: millivolts, milliamperes: field(0, 7) * 50, mismatch: mismatch)
  case .other: return nil
  }
}
