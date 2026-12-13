// Match-dictionary family-protocol fuzz oracle (DeviceKit.md sections 6.2
// and 20.4). Inputs are deterministic 80-byte records. One record validates
// a bounded dictionary, evaluates it against hostile node evidence, or ranks
// a small candidate population under a Driver API window. The oracle
// transcribes validation, value matching, specificity and stable ordering
// independently and compares complete outputs, so malformed package evidence
// cannot become a partial dictionary and an exact ranking tie cannot depend
// on campaign history.
//
// The bytes are oracle input, never a driver-package or registry wire format.
// Integer fields are little endian. Boundary selectors make empty and full
// counts, inverted ranges, impossible masks, exact window edges and ordinary
// values direct one-byte mutations of each other.

private enum MatchFuzzCoding {
  static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
    index < input.count ? input[index] : 0
  }

  static func uint16(_ input: [UInt8], at index: Int) -> UInt16 {
    UInt16(byte(input, at: index)) | UInt16(byte(input, at: index + 1)) << 8
  }

  static func uint32(_ input: [UInt8], at index: Int) -> UInt32 {
    UInt32(byte(input, at: index))
      | UInt32(byte(input, at: index + 1)) << 8
      | UInt32(byte(input, at: index + 2)) << 16
      | UInt32(byte(input, at: index + 3)) << 24
  }

  static func uint64(_ input: [UInt8], at index: Int) -> UInt64 {
    var value: UInt64 = 0
    for offset in 0..<8 {
      value |= UInt64(byte(input, at: index + offset)) << UInt64(offset * 8)
    }
    return value
  }

  /// Boundary-select a score. The valid ceiling, the first invalid value,
  /// zero, one and ordinary values are adjacent mutations rather than rare
  /// products of arbitrary bytes.
  static func score(mode: UInt8, raw: UInt16) -> UInt16 {
    switch mode % 8 {
    case 0: return 0
    case 1: return 1
    case 2: return 999
    case 3: return 1_000
    case 4: return 1_001
    case 5: return UInt16.max
    default: return raw % 1_001
    }
  }

  /// Boundary-select an unsigned integer without overflowing while forming
  /// just-above or scaled evidence.
  static func edge64(_ raw: UInt64, minimum: UInt64, maximum: UInt64) -> UInt64 {
    switch raw & 0x0f {
    case 0: return 0
    case 1: return 1
    case 2: return minimum == 0 ? 0 : minimum - 1
    case 3: return minimum
    case 4: return minimum == UInt64.max ? UInt64.max : minimum + 1
    case 5: return maximum == 0 ? 0 : maximum - 1
    case 6: return maximum
    case 7: return maximum == UInt64.max ? UInt64.max : maximum + 1
    case 8: return UInt64.max
    default:
      guard maximum < UInt64.max else { return raw }
      return raw % (maximum + 1)
    }
  }

  static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
    .violation(.invariant(invariant))
  }
}

/// Family-protocol fuzz oracle for match dictionaries and candidate ranking.
/// Records are independent: no dictionary, property list or candidate state
/// survives between inputs or campaign iterations.
public struct DeviceKitMatchFuzzTarget: Sendable {
  private typealias Coding = MatchFuzzCoding

  private static let recordBytes = 80
  private static let descriptorBytes = 16
  private static let descriptorBase = 8
  private static let maximumForms = 3

  /// The small registered-key population used by the fixture. The final two
  /// selector values are hostile structural evidence: an unknown key and an
  /// exact copy of the first key. Keeping them beside valid keys makes those
  /// rejections ordinary mutations.
  private static let keys = [
    "pci.vendor", "pci.device", "pci.class", "usb.vendor", "usb.product",
    "hid.vendor", "hid.product", "hid.usage", "hid.usagePage", "dt.compatible",
    "net.linkSpeeds",
  ]

  private enum Invariant {
    static let validationMismatch: UInt64 = 1
    static let dictionaryShapeMismatch: UInt64 = 2
    static let matchMismatch: UInt64 = 3
    static let versionShapeMismatch: UInt64 = 4
    static let rankingMismatch: UInt64 = 5
    static let windowLeak: UInt64 = 6
    static let orderShapeMismatch: UInt64 = 7
  }

  private enum Coverage {
    static let validationOperation: UInt64 = 0x10_0000
    static let matchOperation: UInt64 = 0x20_0000
    static let rankingOperation: UInt64 = 0x30_0000
    static let invalidDictionary: UInt64 = 0x2_0000
    static let matched: UInt64 = 0x3_0000
    static let unmatched: UInt64 = 0x4_0000
  }

  private struct RankingCandidateDecode {
    let candidate: MatchCandidate?
    let dictionaryConsistent: Bool
    let versionConsistent: Bool
  }

  public init() {}

  // MARK: Input decoding

  private static func key(selector: UInt8, first: String?, copyFirst: Bool) -> String {
    if copyFirst, let first { return first }
    switch selector % 13 {
    case 11: return "bogus.key"
    default: return keys[Int(selector) % keys.count]
    }
  }

  private static func scalarValue(selector: UInt8, salt: UInt64) -> PropertyValue {
    switch selector % 8 {
    case 0:
      return .u64(Coding.edge64(salt, minimum: 0, maximum: 0x1_0000))
    case 1:
      let magnitude = Coding.edge64(salt, minimum: 0, maximum: 0x1_0000)
      return .i64(selector & 0x40 == 0 ? Int64(bitPattern: magnitude) : -Int64(bitPattern: magnitude & 0x7fff))
    case 2:
      switch salt & 7 {
      case 1: return .f64(0x1p64)
      case 2: return .f64(0x1.fffffffffffffp63)
      case 3: return .f64(.nan)
      case 4: return .f64(.infinity)
      case 5: return .f64(-1)
      default: return .f64(Double(salt % 65_536))
      }
    case 3:
      return .string("value-\(salt % 257)")
    case 4:
      return .bool(salt & 1 != 0)
    case 5:
      return .bytes([UInt8(truncatingIfNeeded: salt), UInt8(truncatingIfNeeded: salt >> 8)])
    case 6:
      return .array([.u64(salt & 0xff), .string("element-\(salt % 17)")])
    default:
      return .dictionary(["nested": .u64(salt)])
    }
  }

  private static func mutated(_ value: PropertyValue) -> PropertyValue {
    switch value {
    case .bool(let x): return .bool(!x)
    case .i64(let x): return .i64(x &+ 1)
    case .u64(let x): return .u64(x &+ 1)
    case .f64(let x): return .f64(x + 1)
    case .string(let x): return .string("~" + x)
    case .bytes(let x): return .bytes(x + [0])
    case .array(let x): return .array(x + [.bool(false)])
    case .dictionary(var x):
      x["mutated"] = .bool(true)
      return .dictionary(x)
    }
  }

  private static func anyCount(_ selector: UInt8) -> Int {
    switch selector & 0x0f {
    case 0: return 0
    case 1: return 1
    case 2: return 2
    case 3: return 63
    case 4: return 64
    case 5: return 65
    default: return Int(selector % 7)
    }
  }

  private static func prefixLength(_ selector: UInt8) -> Int {
    switch selector & 0x0f {
    case 0: return 0
    case 1: return 1
    case 2: return 2
    case 3: return 255
    case 4: return 256
    case 5: return 257
    default: return Int(selector % 41)
    }
  }

  /// Decode one match form. Values and lengths are synthesized from the
  /// record's boundary selectors; no input length can make the oracle copy
  /// unbounded bytes.
  private static func decodeForm(input: [UInt8], descriptor: Int) -> MatchForm {
    let salt = Coding.uint64(input, at: descriptor + 4)
    let selector = Coding.byte(input, at: descriptor + 2)
    switch Coding.byte(input, at: descriptor + 1) % 6 {
    case 0:
      return .scalar(scalarValue(selector: selector, salt: salt))
    case 1:
      let count = anyCount(Coding.byte(input, at: descriptor + 13))
      return .anyOf((0..<count).map {
        scalarValue(selector: selector &+ UInt8(truncatingIfNeeded: $0), salt: salt &+ UInt64($0))
      })
    case 2:
      return .range(
        Coding.edge64(UInt64(Coding.uint32(input, at: descriptor + 4)), minimum: 0, maximum: UInt64.max),
        Coding.edge64(UInt64(Coding.uint32(input, at: descriptor + 8)), minimum: 0, maximum: UInt64.max))
    case 3:
      return .mask(
        mask: Coding.edge64(UInt64(Coding.uint32(input, at: descriptor + 4)), minimum: 0, maximum: UInt64.max),
        bits: Coding.edge64(UInt64(Coding.uint32(input, at: descriptor + 8)), minimum: 0, maximum: UInt64.max))
    case 4:
      let count = prefixLength(Coding.byte(input, at: descriptor + 12))
      return .prefix(String(String(repeating: "prefix", count: (count + 5) / 6).prefix(count)))
    default:
      return .present
    }
  }

  private static func decodeForms(
    input: [UInt8], base: Int
  ) -> [(key: String, form: MatchForm)] {
    let count = Int(Coding.byte(input, at: base + 1) % UInt8(maximumForms)) + 1
    var result: [(key: String, form: MatchForm)] = []
    result.reserveCapacity(count)
    var firstKey: String?
    for index in 0..<count {
      let descriptor = base + descriptorBase + index * descriptorBytes
      let selector = Coding.byte(input, at: descriptor)
      let copyFirst = selector % 13 == 12 && index > 0
      let decodedKey = key(selector: selector, first: firstKey, copyFirst: copyFirst)
      if firstKey == nil { firstKey = decodedKey }
      result.append((decodedKey, decodeForm(input: input, descriptor: descriptor)))
    }
    return result
  }

  private static func decodeScore(input: [UInt8], base: Int) -> UInt16 {
    Coding.score(
      mode: Coding.byte(input, at: base + 2), raw: Coding.uint16(input, at: base + 3))
  }

  // MARK: Independent dictionary validation and matching

  /// Independent transcription of match-dictionary construction validity:
  /// nonempty bounded input, registered unique keys, bounded forms and exact
  /// range/mask/prefix shape. The key membership test uses the fixture's own
  /// table rather than the production registered-name set so a registration
  /// mistake in either direction is visible as a mismatch.
  private static func oracleValidDictionary(
    _ forms: [(key: String, form: MatchForm)], score: UInt16
  ) -> Bool {
    guard !forms.isEmpty, score <= 1_000 else { return false }
    var seen = Set<String>()
    for (key, form) in forms {
      guard keys.contains(key), !seen.contains(key) else { return false }
      seen.insert(key)
      switch form {
      case .anyOf(let values):
        guard !values.isEmpty, values.count <= 64 else { return false }
      case .range(let low, let high):
        guard low <= high else { return false }
      case .mask(let mask, let bits):
        guard mask != 0, bits & ~mask == 0 else { return false }
      case .prefix(let prefix):
        guard !prefix.isEmpty, prefix.count <= 256 else { return false }
      case .scalar, .present:
        break
      }
    }
    return true
  }

  private static func oracleNumeric(_ value: PropertyValue) -> UInt64? {
    switch value {
    case .i64(let x): return x >= 0 ? UInt64(x) : nil
    case .u64(let x): return x
    case .f64(let x): return x >= 0 && x < 0x1p64 ? UInt64(x) : nil
    default: return nil
    }
  }

  /// Independent transcription of one form against exactly one scalar or
  /// compound value. Unlike the element-wise outer rule, a list nested inside
  /// a list is only a value here and is never flattened again.
  private static func oracleValueMatch(_ form: MatchForm, _ property: PropertyValue) -> Bool {
    switch form {
    case .present:
      return true
    case .scalar(let wanted):
      return property == wanted
    case .anyOf(let wanted):
      return wanted.contains(property)
    case .range(let low, let high):
      guard let value = oracleNumeric(property), low <= high else { return false }
      return value >= low && value <= high
    case .mask(let mask, let bits):
      guard let value = oracleNumeric(property) else { return false }
      return value & mask == bits
    case .prefix(let prefix):
      guard case .string(let string) = property else { return false }
      return string.hasPrefix(prefix)
    }
  }

  /// Independent transcription of section 6.2's property-element reading: a
  /// missing property never matches, `present` needs only existence, the
  /// whole property may equal the form, and one direct array element may also
  /// satisfy it. Nested arrays are not recursively flattened.
  private static func oracleFormMatches(_ form: MatchForm, _ property: PropertyValue?) -> Bool {
    guard let property else { return false }
    if case .present = form { return true }
    if oracleValueMatch(form, property) { return true }
    guard case .array(let elements) = property else { return false }
    for element in elements where oracleValueMatch(form, element) { return true }
    return false
  }

  private static func oracleDictionaryMatches(
    _ forms: [(key: String, form: MatchForm)], properties: [String: PropertyValue]
  ) -> Bool {
    for (key, form) in forms where !oracleFormMatches(form, properties[key]) { return false }
    return true
  }

  // MARK: Hostile node evidence for one dictionary

  private static func exactValue(for form: MatchForm) -> PropertyValue {
    switch form {
    case .scalar(let value):
      return value
    case .anyOf(let values):
      return values.first ?? .u64(0)
    case .range(let low, _):
      return .u64(low)
    case .mask(_, let bits):
      return .u64(bits)
    case .prefix(let prefix):
      return .string(prefix + "-suffix")
    case .present:
      return .bool(true)
    }
  }

  private static func floatingNumericEvidence(_ value: PropertyValue) -> PropertyValue {
    guard case .u64(let integer) = value else { return value }
    return .f64(Double(integer))
  }

  /// Construct node evidence from the decoded form rather than trusting a
  /// second independent byte encoding. Exact, one-off, direct-list-element,
  /// nested-list, wrong-type and absent evidence are adjacent mutations.
  /// The mode's high bit presents numeric range/mask evidence through the
  /// floating-point scalar kind, including rounded values at the `UInt64`
  /// conversion boundary.
  private static func propertyEvidence(for form: MatchForm, mode: UInt8) -> PropertyValue? {
    var exact = exactValue(for: form)
    if mode & 0x80 != 0 {
      switch form {
      case .range, .mask:
        exact = floatingNumericEvidence(exact)
      case .scalar, .anyOf, .prefix, .present:
        break
      }
    }
    switch mode & 0x07 {
    case 0:
      return exact
    case 1:
      return mutated(exact)
    case 2:
      return .array([mutated(exact), exact])
    case 3:
      return .array([.array([exact])])
    case 4:
      return .string("wrong-type")
    case 5:
      return nil
    default:
      if case .range(_, let high) = form {
        return .u64(high == UInt64.max ? high : high &+ 1)
      }
      if case .mask(let mask, let bits) = form {
        return .u64(bits ^ (mask == 0 ? 1 : mask))
      }
      return mutated(exact)
    }
  }

  private static func decodeProperties(
    input: [UInt8], base: Int, forms: [(key: String, form: MatchForm)]
  ) -> [String: PropertyValue] {
    var properties: [String: PropertyValue] = [:]
    for (index, entry) in forms.enumerated() {
      let descriptor = base + descriptorBase + index * descriptorBytes
      let mode = Coding.byte(input, at: descriptor + 3)
      if let value = propertyEvidence(for: entry.form, mode: mode) {
        properties[entry.key] = value
      }
    }
    return properties
  }

  // MARK: Candidate ranking input and independent ordering

  private static func rankingProperties() -> [String: PropertyValue] {
    [
      "pci.vendor": .u64(1), "pci.device": .u64(2), "pci.class": .u64(7),
      "usb.vendor": .u64(3), "usb.product": .u64(4),
      "hid.vendor": .u64(5), "hid.product": .u64(6),
      "hid.usage": .u64(8), "hid.usagePage": .u64(9),
    ]
  }

  private static func endVersion(
    input: [UInt8], base: Int
  ) -> (version: DriverAPIVersion?, consistent: Bool) {
    let yearSelector = Coding.byte(input, at: base + 60)
    let monthSelector = Coding.byte(input, at: base + 61)
    let year: UInt16 = switch yearSelector % 8 {
    case 0: 25
    case 1: 26
    case 2: 27
    case 3: 28
    case 4: 99
    case 5: 100
    default: 26 + UInt16(yearSelector % 3)
    }
    let month: UInt16 = switch monthSelector % 16 {
    case 0: 0
    case 1: 1
    case 2: 10
    case 3: 11
    case 4: 12
    case 5: 13
    default: UInt16(monthSelector % 12) + 1
    }
    let version = DriverAPIVersion(year: year, month: month)
    return (version, (version != nil) == oracleValidVersion(year: year, month: month))
  }

  private static func oracleValidVersion(year: UInt16, month: UInt16) -> Bool {
    (26...99).contains(year) && (1...12).contains(month) && (year != 26 || month >= 11)
  }

  private static func linearMonth(_ version: DriverAPIVersion) -> Int {
    Int(version.year) * 12 + Int(version.month) - 1
  }

  private static func candidateVersion(
    end: DriverAPIVersion, mode: UInt8, raw: UInt8
  ) -> (version: DriverAPIVersion?, consistent: Bool) {
    let endLinear = linearMonth(end)
    let linear = switch mode % 8 {
    case 0: endLinear
    case 1: endLinear - 1
    case 2: endLinear - 11
    case 3: endLinear - 12
    case 4: endLinear + 1
    case 5: endLinear - Int(raw % 15)
    case 6: endLinear + Int(raw % 6)
    default: endLinear - 2
    }
    // Arithmetic before the zero month is absent fixture evidence rather than
    // a constructable malformed YY.M pair. Positive arithmetic is exact
    // construction evidence and is compared with the independent validity rule.
    guard linear >= 0, linear <= Int(UInt16.max) * 12 + 11 else {
      return (nil, true)
    }
    let year = UInt16(linear / 12)
    let month = UInt16(linear % 12 + 1)
    let version = DriverAPIVersion(year: year, month: month)
    return (version, (version != nil) == oracleValidVersion(year: year, month: month))
  }

  private static func rankingCandidate(
    input: [UInt8], base: Int, index: Int, end: DriverAPIVersion,
    properties: [String: PropertyValue]
  ) -> RankingCandidateDecode {
    let descriptor = base + 8 + index * 12
    var mask = UInt16(Coding.byte(input, at: descriptor))
      | UInt16(Coding.byte(input, at: descriptor + 1) & 1) << 8
    if mask == 0 { mask = UInt16(1) << UInt16(Coding.byte(input, at: descriptor + 6) % 9) }

    var forms: [(key: String, form: MatchForm)] = []
    let mismatch = Coding.byte(input, at: descriptor + 1) & 2 != 0
    for keyIndex in 0..<9 where mask & (UInt16(1) << UInt16(keyIndex)) != 0 {
      let key = keys[keyIndex]
      guard let exact = properties[key] else {
        return RankingCandidateDecode(
          candidate: nil, dictionaryConsistent: false, versionConsistent: true)
      }
      let value: PropertyValue = mismatch && forms.isEmpty ? mutated(exact) : exact
      forms.append((key, .scalar(value)))
    }
    let score = Coding.score(
      mode: Coding.byte(input, at: descriptor + 2), raw: Coding.uint16(input, at: descriptor + 3))
    let dictionary = MatchDictionary(forms: forms, score: score)
    let dictionaryConsistent = (dictionary != nil) == oracleValidDictionary(forms, score: score)
    let versionEvidence = candidateVersion(
      end: end, mode: Coding.byte(input, at: descriptor + 5),
      raw: Coding.byte(input, at: descriptor + 6))
    var candidate: MatchCandidate?
    if let dictionary, let api = versionEvidence.version {
      candidate = MatchCandidate(
        package: "package-\(index)", driver: "driver-\(index)",
        dictionary: dictionary, driverAPI: api)
    }
    return RankingCandidateDecode(
      candidate: candidate, dictionaryConsistent: dictionaryConsistent,
      versionConsistent: versionEvidence.consistent)
  }

  private static func oracleIsBusIdentity(_ dictionary: MatchDictionary) -> Bool {
    let names = Set(dictionary.forms.map(\.key))
    return (names.contains("pci.vendor") && names.contains("pci.device"))
      || (names.contains("usb.vendor") && names.contains("usb.product"))
      || (names.contains("hid.vendor") && names.contains("hid.product"))
  }

  private static func oracleConstrainsVendor(_ dictionary: MatchDictionary) -> Bool {
    dictionary.forms.contains {
      $0.key == "pci.vendor" || $0.key == "usb.vendor" || $0.key == "hid.vendor"
    }
  }

  private static func oracleWithinWindow(_ version: DriverAPIVersion, end: DriverAPIVersion) -> Bool {
    let mine = linearMonth(version)
    let last = linearMonth(end)
    return mine > last - 12 && mine <= last
  }

  /// Independent transcription of section 6.2's exact tie order: specificity
  /// count, bus identity, declared score, vendor constraint, recency, and no
  /// ordering inversion for exact remaining ties.
  private static func oracleOutranks(_ a: MatchCandidate, _ b: MatchCandidate) -> Bool {
    let aCount = a.dictionary.forms.count
    let bCount = b.dictionary.forms.count
    if aCount != bCount { return aCount > bCount }
    let aIdentity = oracleIsBusIdentity(a.dictionary)
    let bIdentity = oracleIsBusIdentity(b.dictionary)
    if aIdentity != bIdentity { return aIdentity }
    if a.dictionary.score != b.dictionary.score { return a.dictionary.score > b.dictionary.score }
    let aVendor = oracleConstrainsVendor(a.dictionary)
    let bVendor = oracleConstrainsVendor(b.dictionary)
    if aVendor != bVendor { return aVendor }
    if a.driverAPI != b.driverAPI {
      return linearMonth(a.driverAPI) > linearMonth(b.driverAPI)
    }
    return false
  }

  private static func oracleRanked(
    candidates: [MatchCandidate], properties: [String: PropertyValue], end: DriverAPIVersion
  ) -> [MatchCandidate] {
    let matching = candidates.filter {
      oracleDictionaryMatches(
        $0.dictionary.forms.map { (key: $0.key, form: $0.form) }, properties: properties)
        && oracleWithinWindow($0.driverAPI, end: end)
    }
    var ordered: [MatchCandidate] = []
    for candidate in matching {
      var position = ordered.count
      while position > 0 && oracleOutranks(candidate, ordered[position - 1]) {
        position -= 1
      }
      ordered.insert(candidate, at: position)
    }
    return ordered
  }

  // MARK: Operations

  private static func executeValidation(
    input: [UInt8], base: Int, forms: [(key: String, form: MatchForm)],
    coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let score = decodeScore(input: input, base: base)
    let expectedValid = oracleValidDictionary(forms, score: score)
    let actual = MatchDictionary(forms: forms, score: score)
    guard (actual != nil) == expectedValid else {
      return Coding.violation(Invariant.validationMismatch)
    }
    coverage.insert(Coverage.validationOperation | (expectedValid ? 1 : 2))
    guard let actual else { return nil }
    guard actual.score == score, actual.forms.count == forms.count else {
      return Coding.violation(Invariant.dictionaryShapeMismatch)
    }
    for index in forms.indices
    where actual.forms[index].key != forms[index].key || actual.forms[index].form != forms[index].form {
      return Coding.violation(Invariant.dictionaryShapeMismatch)
    }
    return nil
  }

  private static func executeMatch(
    input: [UInt8], base: Int, forms: [(key: String, form: MatchForm)],
    coverage: inout Set<UInt64>, budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome? {
    let score = decodeScore(input: input, base: base)
    let expectedValid = oracleValidDictionary(forms, score: score)
    let decodedDictionary = MatchDictionary(forms: forms, score: score)
    guard (decodedDictionary != nil) == expectedValid else {
      return Coding.violation(Invariant.validationMismatch)
    }
    guard let dictionary = decodedDictionary else {
      coverage.insert(Coverage.matchOperation | Coverage.invalidDictionary)
      return nil
    }
    let properties = decodeProperties(input: input, base: base, forms: forms)
    for _ in properties {
      guard budget.consume() else { return .incomplete }
    }
    let actual = dictionary.matches(properties)
    let expected = oracleDictionaryMatches(forms, properties: properties)
    guard actual == expected else { return Coding.violation(Invariant.matchMismatch) }
    coverage.insert(Coverage.matchOperation | (actual ? Coverage.matched : Coverage.unmatched))
    return nil
  }

  private static func executeRanking(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>, budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome? {
    let endEvidence = endVersion(input: input, base: base)
    guard endEvidence.consistent else {
      return Coding.violation(Invariant.versionShapeMismatch)
    }
    guard let end = endEvidence.version else {
      coverage.insert(Coverage.rankingOperation | 0x80)
      return nil
    }
    let properties = rankingProperties()
    var candidates: [MatchCandidate] = []
    for index in 0..<4 {
      guard budget.consume() else { return .incomplete }
      let decoded = rankingCandidate(
        input: input, base: base, index: index, end: end, properties: properties)
      guard decoded.dictionaryConsistent else {
        return Coding.violation(Invariant.validationMismatch)
      }
      guard decoded.versionConsistent else {
        return Coding.violation(Invariant.versionShapeMismatch)
      }
      if let candidate = decoded.candidate {
        candidates.append(candidate)
      }
    }
    let actual = rankedCandidates(for: properties, among: candidates, windowEnd: end)
    let expected = oracleRanked(candidates: candidates, properties: properties, end: end)
    guard actual == expected else { return Coding.violation(Invariant.rankingMismatch) }
    for candidate in actual where !oracleWithinWindow(candidate.driverAPI, end: end) {
      return Coding.violation(Invariant.windowLeak)
    }
    if actual.count > 1 {
      for index in 0..<(actual.count - 1)
      where oracleOutranks(actual[index + 1], actual[index]) {
        return Coding.violation(Invariant.orderShapeMismatch)
      }
    }
    coverage.insert(Coverage.rankingOperation | UInt64(actual.count))
    return nil
  }

  /// Execute one input. Every record, form-bearing node property and decoded
  /// candidate consumes cooperative budget before use; incomplete execution
  /// is reported rather than passing partial work.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let operation = Coding.byte(input, at: base) % 3
      let forms = operation != 2 ? Self.decodeForms(input: input, base: base) : []
      for _ in forms {
        guard budget.consume() else { return .incomplete }
      }
      let outcome: DeviceKitFuzzOutcome?
      switch operation {
      case 0:
        outcome = Self.executeValidation(input: input, base: base, forms: forms, coverage: &coverage)
      case 1:
        outcome = Self.executeMatch(
          input: input, base: base, forms: forms, coverage: &coverage, budget: &budget)
      default:
        outcome = Self.executeRanking(input: input, base: base, coverage: &coverage, budget: &budget)
      }
      if let outcome { return outcome }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one match-dictionary campaign closure.
public func executeDeviceKitMatchFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitMatchFuzzTarget().execute(input: input, budget: &budget)
}
