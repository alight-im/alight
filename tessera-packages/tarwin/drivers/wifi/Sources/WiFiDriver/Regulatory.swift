/// Radio band, channel geometry and regulatory admission evidence.
///
/// Channel numbers are not unique across Wi-Fi bands: channel 1 exists in
/// both 2.4 GHz and 6 GHz, and a bare integer therefore cannot be tuning
/// evidence. `WiFiChannel` makes band membership part of the value and
/// admits only primary-channel shapes the station can scan. Regulatory
/// policy is explicit evidence supplied by the composition rather than a
/// database hidden inside the driver: a rule says whether initiating
/// transmissions during scanning is allowed, whether the station must
/// listen passively first, or whether the channel is unusable, together
/// with the transmit-power ceiling the hardware must enforce.

/// The frequency band a primary channel belongs to.
public enum WiFiBand: UInt8, Equatable, Hashable, Sendable, CaseIterable {
  case band2GHz
  case band5GHz
  case band6GHz
}

/// One validated primary channel, unambiguous across bands.
public struct WiFiChannel: Equatable, Hashable, Sendable, Comparable, ExpressibleByIntegerLiteral {
  /// Standard 20 MHz primary channels in the 5 GHz band. Channel numbers
  /// outside this raster either are not primary 20 MHz channels or belong
  /// to width-specific raster arithmetic the station does not scan directly.
  private static let standard5GHzNumbers: Set<UInt8> = [
    32, 36, 40, 44, 48, 52, 56, 60, 64, 68, 96, 100, 104, 108, 112, 116, 120,
    124, 128, 132, 136, 140, 144, 149, 153, 157, 161, 165, 169, 173, 177,
  ]

  public let band: WiFiBand
  public let number: UInt8

  /// Validates one band-qualified primary channel. The 2.4 GHz raster is
  /// channels 1...14, the 5 GHz raster is the standard primary-channel set
  /// above, and 20 MHz channels in 6 GHz are channel 1 and every fourth
  /// channel number through 233 of the five-megahertz channel index.
  public init?(band: WiFiBand, number: UInt8) {
    switch band {
    case .band2GHz:
      guard (1...14).contains(number) else { return nil }
    case .band5GHz:
      guard Self.standard5GHzNumbers.contains(number) else { return nil }
    case .band6GHz:
      guard (1...233).contains(number), number % 4 == 1 else { return nil }
    }
    self.band = band
    self.number = number
  }

  /// Integer literals are the historical 2.4 GHz channel spelling used by
  /// station configuration. They exist only for source compatibility; a
  /// literal outside that raster is a programming error, not runtime radio
  /// input.
  public init(integerLiteral value: UInt8) {
    guard let channel = Self(band: .band2GHz, number: value) else {
      preconditionFailure("invalid 2.4 GHz Wi-Fi channel literal")
    }
    self = channel
  }

  /// Constructs the valid channels of an inclusive 2.4 GHz range. Invalid
  /// ends produce an empty range rather than silently clamping configuration.
  public static func band2GHzChannels(_ numbers: ClosedRange<UInt8>) -> [WiFiChannel] {
    numbers.compactMap { Self(band: .band2GHz, number: $0) }
  }

  /// Centre frequency in megahertz. These relations are the wireless
  /// contract's public numbering, not implementation constants: channel 1
  /// is 2412 MHz in 2.4 GHz, channel 36 is 5180 MHz in 5 GHz and 6 GHz
  /// channel 1 is 5955 MHz.
  public var centerFrequencyMHz: UInt32 {
    switch band {
    case .band2GHz:
      return number == 14 ? 2484 : 2407 + UInt32(number) * 5
    case .band5GHz:
      return 5000 + UInt32(number) * 5
    case .band6GHz:
      return 5950 + UInt32(number) * 5
    }
  }

  /// Whether this is a 6 GHz preferred scanning channel. PSCs are
  /// channel 5 and then every sixteenth channel through 229.
  public var isPreferredScanningChannel: Bool {
    band == .band6GHz && number >= 5 && number <= 229 && (number - 5) % 16 == 0
  }

  public static func < (left: Self, right: Self) -> Bool {
    if left.band != right.band { return left.band.rawValue < right.band.rawValue }
    return left.number < right.number
  }
}

/// What the regulatory evidence permits the station to do on a channel.
public enum WiFiChannelUse: Equatable, Sendable {
  /// The station may initiate probe transmissions while scanning.
  case activeScanning
  /// The station must first listen passively. Once a network is heard,
  /// ordinary association traffic is still governed by the same domain's
  /// power ceiling; this case is not a prohibition on joining.
  case passiveScanningOnly
  /// The channel may not be used at all.
  case prohibited

  /// Whether scanning may tune the channel at all.
  public var scannable: Bool { self != .prohibited }
  /// Whether a directed probe may be emitted while scanning.
  public var probesActively: Bool { self == .activeScanning }
}

/// The regulatory decision applying to one channel.
public struct WiFiRegulatoryDecision: Equatable, Sendable {
  public let use: WiFiChannelUse
  /// The domain's EIRP ceiling in dBm, or nil when the rule supplies no
  /// tighter ceiling than the hardware's own minimum capability. The radio
  /// family remains responsible for enforcing it in transmission hardware.
  public let maximumTransmitPowerdBm: Int?

  public init(use: WiFiChannelUse, maximumTransmitPowerdBm: Int? = nil) {
    self.use = use
    self.maximumTransmitPowerdBm = maximumTransmitPowerdBm
  }
}

/// One contiguous regulatory rule inside one band.
public struct WiFiRegulatoryRule: Equatable, Sendable {
  public let band: WiFiBand
  public let firstChannel: UInt8
  public let lastChannel: UInt8
  public let decision: WiFiRegulatoryDecision

  /// Validates the channel interval. Both ends must be valid primary
  /// channels of the same band; interior channel coverage follows channel
  /// number order even where a band's valid raster is sparse.
  public init?(
    band: WiFiBand, firstChannel: UInt8, lastChannel: UInt8,
    decision: WiFiRegulatoryDecision
  ) {
    guard firstChannel <= lastChannel,
      WiFiChannel(band: band, number: firstChannel) != nil,
      WiFiChannel(band: band, number: lastChannel) != nil
    else { return nil }
    self.band = band
    self.firstChannel = firstChannel
    self.lastChannel = lastChannel
    self.decision = decision
  }

  /// Whether `channel` is numerically inside this rule's band interval.
  public func contains(_ channel: WiFiChannel) -> Bool {
    channel.band == band && channel.number >= firstChannel && channel.number <= lastChannel
  }
}

/// The operating-environment byte of a Country element. Values 1...6 name
/// the standard operating-class tables; the ASCII forms are the original
/// 802.11d environments. The byte is evidence about where the advertised
/// rules apply, never a substitute for the system's own location evidence.
public enum WiFiCountryEnvironment: Equatable, Sendable {
  case operatingClassTable(UInt8)
  case all
  case indoorOnly
  case outdoorOnly
  case nonCountryEntity

  /// Validates the exact byte spelling admitted by the Country element.
  /// Other bytes are malformed rather than unknown extensibility because
  /// the field decides which regulatory interpretation applies.
  public init?(byte: UInt8) {
    switch byte {
    case 1...6: self = .operatingClassTable(byte)
    case 0x20: self = .all
    case 0x49: self = .indoorOnly  // 'I'
    case 0x4f: self = .outdoorOnly  // 'O'
    case 0x58: self = .nonCountryEntity  // 'X'
    default: return nil
    }
  }
}

/// One three-byte regulatory record inside a Country element. The
/// first-byte union is part of the wire contract: values up to 200 are a
/// channel/power subband, while 201...255 are an operating-extension
/// identifier followed by an operating class and coverage class.
public enum WiFiCountryTriplet: Equatable, Sendable {
  /// First channel, count of channels in that band's channel raster and
  /// signed maximum transmit power in dBm.
  case subband(firstChannel: UInt8, channelCount: UInt8, maximumTransmitPowerdBm: Int)
  /// Operating-extension identifier, regulatory operating class and
  /// coverage class. These records are preserved exactly. They do not by
  /// themselves carry a transmit-power ceiling, so the driver never invents
  /// one from a mutable regional table.
  case operatingClass(extensionIdentifier: UInt8, operatingClass: UInt8, coverageClass: UInt8)
}

/// The exact regulatory claim carried by one Country element.
///
/// Parsing is strict: the element length is even and at least six bytes,
/// padding exists only where the specification's triplet/padding layout
/// permits it and is zero, subband channel counts are nonzero, expanded
/// channels must exist in the 2.4 or 5 GHz primary raster, channel coverage
/// may not overlap, first-channel fields are monotonically increasing, and
/// operating-extension identifiers likewise advance. Because Country was
/// defined before the 6 GHz channel plan and low 6 GHz numbers overlap the
/// 2.4 GHz numbering space, these triplets never create 6 GHz evidence.
public struct WiFiCountryEvidence: Equatable, Sendable {
  /// ISO-style two-letter country evidence, `00`, or `XX` for a noncountry
  /// entity. This is identity evidence only; no regional policy is looked
  /// up from it inside the driver.
  public let region: String
  public let environment: WiFiCountryEnvironment
  public let triplets: [WiFiCountryTriplet]
  /// Expanded channel-to-power claims of the subband triplets, indexed once
  /// at parse time. The finite Country element length bounds this table, so
  /// later lookup cost does not depend on frame or scan history.
  private let powerCeilings: [WiFiChannel: Int]

  /// Parses the element payload after its identifier and length bytes.
  public init?(bytes: [UInt8]) {
    // Linux's long-running interoperability note applies here as well:
    // although one reading of the specification gives eight as the minimum,
    // deployed equipment emits the six-byte one-triplet form. Six is still
    // exact: three bytes of country string followed by one full triplet.
    guard bytes.count >= 6, bytes.count % 2 == 0 else { return nil }
    guard let region = Self.region(bytes[0], bytes[1]),
      let environment = WiFiCountryEnvironment(byte: bytes[2])
    else { return nil }
    if environment == .nonCountryEntity, region != "XX" { return nil }

    var triplets: [WiFiCountryTriplet] = []
    var ceilings: [WiFiChannel: Int] = [:]
    var position = 3
    var previousFirstChannel = 0
    var previousExtensionIdentifier = 200
    while position < bytes.count {
      let remaining = bytes.count - position
      if remaining == 1 {
        // An even-length element containing an even number of triplets has
        // one zero padding octet. Any other trailing shape is malformed.
        guard bytes[position] == 0 else { return nil }
        position += 1
        continue
      }
      guard remaining >= 3 else { return nil }
      let first = bytes[position]
      let second = bytes[position + 1]
      let third = bytes[position + 2]
      if first <= 200 {
        guard second != 0, first > previousFirstChannel else { return nil }
        previousFirstChannel = Int(first)
        let power = Int(Int8(bitPattern: third))
        let triplet = WiFiCountryTriplet.subband(
          firstChannel: first, channelCount: second, maximumTransmitPowerdBm: power)
        guard let expanded = Self.expand(firstChannel: first, channelCount: second)
        else { return nil }
        for channel in expanded {
          // Repeated coverage is ambiguous evidence even when two records
          // happen to carry the same power value.
          guard ceilings[channel] == nil else { return nil }
          ceilings[channel] = power
        }
        triplets.append(triplet)
      } else {
        guard first > previousExtensionIdentifier, third <= 31 else { return nil }
        previousExtensionIdentifier = Int(first)
        triplets.append(
          .operatingClass(
            extensionIdentifier: first, operatingClass: second, coverageClass: third))
      }
      position += 3
    }
    guard position == bytes.count, !triplets.isEmpty else { return nil }
    self.region = region
    self.environment = environment
    self.triplets = triplets
    powerCeilings = ceilings
  }

  /// Region identity accepted by the station's regulatory-domain evidence.
  /// The first two bytes are either uppercase letters or exactly `00`;
  /// lowercase and control bytes are malformed rather than normalized.
  private static func region(_ first: UInt8, _ second: UInt8) -> String? {
    if first == 0x30, second == 0x30 { return "00" }
    guard (0x41...0x5a).contains(first), (0x41...0x5a).contains(second) else { return nil }
    return String(decoding: [first, second], as: UTF8.self)
  }

  /// Expands the specification's count-of-channels form. In 2.4 GHz the
  /// raster advances by one channel; in 5 GHz primary 20 MHz channels
  /// advance by four channel numbers. Interior gaps in the 5 GHz list are
  /// not invented channels: every expanded number must itself be valid.
  private static func expand(firstChannel: UInt8, channelCount: UInt8) -> [WiFiChannel]? {
    let band: WiFiBand
    let stride: Int
    if (1...14).contains(firstChannel) {
      band = .band2GHz
      stride = 1
    } else if WiFiChannel(band: .band5GHz, number: firstChannel) != nil {
      band = .band5GHz
      stride = 4
    } else {
      return nil
    }
    var channels: [WiFiChannel] = []
    for index in 0..<Int(channelCount) {
      let number = Int(firstChannel) + index * stride
      guard number <= Int(UInt8.max), let channel = WiFiChannel(
        band: band, number: UInt8(number))
      else { return nil }
      channels.append(channel)
    }
    return channels
  }

  /// The Country element's maximum transmit power for one channel before
  /// any Power Constraint reduction. Absence means the element made no
  /// affirmative subband claim for the channel; operating-class records are
  /// intentionally not expanded into power because they do not carry one.
  public func maximumTransmitPower(for channel: WiFiChannel) -> Int? {
    powerCeilings[channel]
  }
}

/// The regulatory evidence one network announcement carries. Country data
/// and the Power Constraint element are kept together only after strict
/// parsing; neither is authority by itself because both are network-controlled
/// bytes.
public struct WiFiRegulatoryObservation: Equatable, Sendable {
  public let country: WiFiCountryEvidence?
  /// Local power constraint in dB. Zero is the specification's meaning of
  /// an absent constraint when a Country ceiling exists.
  public let powerConstraintDb: UInt8

  public init(country: WiFiCountryEvidence?, powerConstraintDb: UInt8 = 0) {
    self.country = country
    self.powerConstraintDb = powerConstraintDb
  }

  /// The announcement's effective ceiling for one channel, or nil when it
  /// makes no exact power claim. The reduction is subtractive even when the
  /// result is negative; clamping would invent permission the bytes did not
  /// carry.
  public func maximumTransmitPower(for channel: WiFiChannel) -> Int? {
    guard let power = country?.maximumTransmitPower(for: channel) else { return nil }
    return power - Int(powerConstraintDb)
  }
}

/// A complete regulatory-domain evidence set. Rules are exact and may not
/// overlap; a channel covered by no rule is prohibited. The composition
/// normally derives this value from location, firmware or system regulatory
/// service evidence. The driver deliberately contains no mutable world
/// regulatory database.
public struct WiFiRegulatoryDomain: Equatable, Sendable {
  /// ISO-style two-letter region evidence, or `00` for the conservative
  /// world domain. The string is evidence identity only; all behavior comes
  /// from the rules.
  public let region: String
  public let rules: [WiFiRegulatoryRule]
  /// Exact decisions indexed by the finite validated channel raster. Scan
  /// admission is therefore constant-time rather than a linear walk over
  /// whatever regional evidence a composition supplied.
  private let decisionsByChannel: [WiFiChannel: WiFiRegulatoryDecision]

  /// Validates region identity and pairwise rule overlap. Overlapping rules
  /// are ambiguous evidence and fail closed rather than being resolved by
  /// order.
  public init?(region: String, rules: [WiFiRegulatoryRule]) {
    guard Self.validRegion(region) else { return nil }
    for left in rules.indices {
      for right in rules.indices where right > left {
        let a = rules[left], b = rules[right]
        guard a.band != b.band || a.lastChannel < b.firstChannel || b.lastChannel < a.firstChannel
        else { return nil }
      }
    }
    self.region = region
    self.rules = rules
    decisionsByChannel = Self.index(rules)
  }

  private init(uncheckedRegion region: String, rules: [WiFiRegulatoryRule]) {
    self.region = region
    self.rules = rules
    decisionsByChannel = Self.index(rules)
  }

  private static func index(_ rules: [WiFiRegulatoryRule])
    -> [WiFiChannel: WiFiRegulatoryDecision]
  {
    var decisions: [WiFiChannel: WiFiRegulatoryDecision] = [:]
    for rule in rules {
      for number in rule.firstChannel...rule.lastChannel {
        guard let channel = WiFiChannel(band: rule.band, number: number) else { continue }
        decisions[channel] = rule.decision
      }
    }
    return decisions
  }

  private static func validRegion(_ region: String) -> Bool {
    region == "00"
      || (region.count == 2 && region.allSatisfy { character in
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1
        else { return false }
        return (65...90).contains(scalar.value)
      })
  }

  /// The conservative domain used when no better evidence exists. Channels
  /// 1...11 may be actively scanned, 12 and 13 require passive evidence and
  /// channel 14 is prohibited. The 5 and 6 GHz bands require explicit
  /// regional evidence: their availability and scan permissions are not
  /// universal enough to infer safely.
  public static let conservativeWorldwide: WiFiRegulatoryDomain = {
    func rule(
      _ band: WiFiBand, _ first: UInt8, _ last: UInt8, _ use: WiFiChannelUse,
      power: Int? = nil
    ) -> WiFiRegulatoryRule {
      guard let rule = WiFiRegulatoryRule(
        band: band, firstChannel: first, lastChannel: last,
        decision: WiFiRegulatoryDecision(use: use, maximumTransmitPowerdBm: power))
      else { preconditionFailure("invalid conservative Wi-Fi regulatory rule") }
      return rule
    }
    return WiFiRegulatoryDomain(
      uncheckedRegion: "00",
      rules: [
        rule(.band2GHz, 1, 11, .activeScanning),
        rule(.band2GHz, 12, 13, .passiveScanningOnly),
      ])
  }()

  /// The exact decision for one channel. Absence of affirmative evidence is
  /// prohibition, never implicit permission.
  public func decision(for channel: WiFiChannel) -> WiFiRegulatoryDecision {
    decisionsByChannel[channel] ?? WiFiRegulatoryDecision(use: .prohibited)
  }

  /// The power ceiling for `channel` after one network announcement has
  /// been applied as tightening evidence. Scan permission and availability
  /// never change through this query. A same-region announced ceiling lowers
  /// the domain ceiling or supplies one where the domain had none; a foreign
  /// region, absent Country element or channel the announcement does not
  /// cover leaves the authoritative ceiling exactly unchanged.
  public func powerCeiling(
    for channel: WiFiChannel, constrainedBy observation: WiFiRegulatoryObservation?
  ) -> Int? {
    let base = decision(for: channel).maximumTransmitPowerdBm
    guard let observation, observation.country?.region == region,
      let announced = observation.maximumTransmitPower(for: channel)
    else { return base }
    if let base { return min(base, announced) }
    return announced
  }

  /// Applies a same-region network announcement as a power-only narrowing
  /// of this independently authoritative domain.
  ///
  /// Network-controlled bytes may tighten but never widen regulatory
  /// evidence. Consequently scan permission and channel availability remain
  /// exactly this domain's: a Country element cannot make a prohibited
  /// channel usable, cannot turn passive scanning into active scanning and
  /// cannot raise a power ceiling. Where both the domain and the announcement
  /// carry a ceiling the lower one survives; where only the announcement
  /// carries one it becomes the domain's new ceiling. Channels the element
  /// does not mention keep their existing power rule because one network's
  /// announcement is not evidence that the system's whole regional domain
  /// has no such channel.
  ///
  /// Returns nil when there is no Country element or its region identity is
  /// not this domain's. The caller then keeps its original evidence and may
  /// surface the mismatch as composition policy; the driver never resolves a
  /// conflict by silently preferring network-controlled bytes. Operating-class
  /// triplets are preserved in the observation but produce no power narrowing
  /// because they carry no transmit-power byte.
  public func powerConstrained(
    by observation: WiFiRegulatoryObservation
  ) -> WiFiRegulatoryDomain? {
    guard let country = observation.country, country.region == region else { return nil }
    var narrowedRules: [WiFiRegulatoryRule] = []
    for channel in decisionsByChannel.keys.sorted() {
      guard let base = decisionsByChannel[channel] else { continue }
      let power = powerCeiling(for: channel, constrainedBy: observation)
      guard let rule = WiFiRegulatoryRule(
        band: channel.band, firstChannel: channel.number, lastChannel: channel.number,
        decision: WiFiRegulatoryDecision(use: base.use, maximumTransmitPowerdBm: power))
      else { continue }
      narrowedRules.append(rule)
    }
    return WiFiRegulatoryDomain(uncheckedRegion: region, rules: narrowedRules)
  }
}
