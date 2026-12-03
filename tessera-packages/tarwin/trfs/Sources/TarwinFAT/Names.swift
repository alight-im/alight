/// Names of FAT directory entries: the 8.3 short name every entry has, the
/// long name VFAT stores beside it in UTF-16, and the comparison the format
/// uses (case-insensitive by code unit, so two spellings of one name are one
/// entry).

/// Code page 437, the usual OEM encoding of short names, for bytes 0x80
/// and above.
let fatOemHigh: [UInt16] = [
  0x00c7, 0x00fc, 0x00e9, 0x00e2, 0x00e4, 0x00e0, 0x00e5, 0x00e7,
  0x00ea, 0x00eb, 0x00e8, 0x00ef, 0x00ee, 0x00ec, 0x00c4, 0x00c5,
  0x00c9, 0x00e6, 0x00c6, 0x00f4, 0x00f6, 0x00f2, 0x00fb, 0x00f9,
  0x00ff, 0x00d6, 0x00dc, 0x00a2, 0x00a3, 0x00a5, 0x20a7, 0x0192,
  0x00e1, 0x00ed, 0x00f3, 0x00fa, 0x00f1, 0x00d1, 0x00aa, 0x00ba,
  0x00bf, 0x2310, 0x00ac, 0x00bd, 0x00bc, 0x00a1, 0x00ab, 0x00bb,
  0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556,
  0x2555, 0x2563, 0x2551, 0x2557, 0x255d, 0x255c, 0x255b, 0x2510,
  0x2514, 0x2534, 0x252c, 0x251c, 0x2500, 0x253c, 0x255e, 0x255f,
  0x255a, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256c, 0x2567,
  0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256b,
  0x256a, 0x2518, 0x250c, 0x2588, 0x2584, 0x258c, 0x2590, 0x2580,
  0x03b1, 0x00df, 0x0393, 0x03c0, 0x03a3, 0x03c3, 0x00b5, 0x03c4,
  0x03a6, 0x0398, 0x03a9, 0x03b4, 0x221e, 0x03c6, 0x03b5, 0x2229,
  0x2261, 0x00b1, 0x2265, 0x2264, 0x2320, 0x2321, 0x00f7, 0x2248,
  0x00b0, 0x2219, 0x00b7, 0x221a, 0x207f, 0x00b2, 0x25a0, 0x00a0,
]

/// Upper case of every UTF-16 code unit by Unicode's simple mapping; a unit
/// whose upper case is not one unit of the basic plane stays as it is.
private let fatUpcaseTable: [UInt16] = {
  var table = [UInt16](repeating: 0, count: 65536)
  for value in 0..<65536 {
    var upper = UInt16(value)
    if value < 0x80 {
      if value >= 97 && value <= 122 { upper = UInt16(value - 32) }
    } else if let scalar = Unicode.Scalar(UInt32(value)) {
      let mapped = scalar.properties.uppercaseMapping.unicodeScalars
      if mapped.count == 1, let first = mapped.first, first.value <= 0xffff {
        upper = UInt16(first.value)
      }
    }
    table[value] = upper
  }
  return table
}()

/// The key two names share when the format holds them to be one name.
func fatKey(_ units: [UInt16]) -> [UInt16] { units.map { fatUpcaseTable[Int($0)] } }

/// UTF-16 of a name given as bytes, nil when the bytes are not UTF-8.
func fatUnits(_ name: [UInt8]) -> [UInt16]? {
  guard let text = String(validating: name, as: UTF8.self) else { return nil }
  return Array(text.utf16)
}

/// UTF-8 of a stored name, nil when it is not a name the wire can carry:
/// empty, an unpaired surrogate, a control character, a separator, `.`,
/// `..`, or more than 255 bytes.
func fatDisplay(_ units: [UInt16]) -> [UInt8]? {
  guard !units.isEmpty, units.count <= 255 else { return nil }
  var index = 0
  while index < units.count {
    let unit = units[index]
    if unit < 0x20 || unit == 0x2f { return nil }
    if (0xd800...0xdbff).contains(unit) {
      guard index + 1 < units.count, (0xdc00...0xdfff).contains(units[index + 1]) else {
        return nil
      }
      index += 1
    } else if (0xdc00...0xdfff).contains(unit) {
      return nil
    }
    index += 1
  }
  let bytes = Array(String(decoding: units, as: UTF16.self).utf8)
  guard bytes.count <= 255, bytes != [46], bytes != [46, 46] else { return nil }
  return bytes
}

/// A name a new entry may take: what `fatDisplay` allows, without the
/// characters the format reserves and without a trailing dot or space,
/// which other systems strip.
func fatNewName(_ name: [UInt8]) -> [UInt16]? {
  guard let units = fatUnits(name), fatDisplay(units) != nil, let last = units.last,
    last != 0x2e, last != 0x20
  else { return nil }
  for unit in units where unit < 0x80 && "\"*/:<>?\\|\u{7f}".utf8.contains(UInt8(unit)) {
    return nil
  }
  return units
}

private func shortLegal(_ unit: UInt16) -> Bool {
  guard unit > 0x20, unit < 0x7f else { return false }
  return !"\"*+,./:;<=>?[\\]|".utf8.contains(UInt8(unit))
}
private func lower(_ unit: UInt16) -> Bool { unit >= 97 && unit <= 122 }
private func upper(_ unit: UInt16) -> Bool { unit >= 65 && unit <= 90 }

/// The 11 bytes and the case flags of a name that needs no long entry: one
/// to eight characters, an optional extension of one to three, each part in
/// one case.
func fatExactShort(_ units: [UInt16]) -> (short: [UInt8], flags: UInt8)? {
  let parts = units.split(separator: 0x2e, omittingEmptySubsequences: false)
  guard parts.count <= 2, (1...8).contains(parts[0].count),
    parts.count == 1 || (1...3).contains(parts[1].count), units.allSatisfy({ $0 == 0x2e || shortLegal($0) })
  else { return nil }
  var short = [UInt8](repeating: 0x20, count: 11)
  var flags: UInt8 = 0
  for (index, part) in parts.enumerated() {
    let hasLower = part.contains(where: lower)
    if hasLower && part.contains(where: upper) { return nil }
    if hasLower { flags |= index == 0 ? 0x08 : 0x10 }
    for (offset, unit) in part.enumerated() {
      short[(index == 0 ? 0 : 8) + offset] = UInt8(fatUpcaseTable[Int(unit)])
    }
  }
  return (short, flags)
}

/// A short name for a long one that no entry of the directory holds: the
/// name's first characters and a numeric tail, then, once four tails are
/// taken, two characters and four digits of the name's hash, so that a
/// directory of similar names does not try every tail.
func fatAlias(_ units: [UInt16], taken: Set<[UInt8]>) -> [UInt8]? {
  var end = units.count
  while end > 0, units[end - 1] == 0x2e || units[end - 1] == 0x20 { end -= 1 }
  var start = 0
  while start < end, units[start] == 0x2e || units[start] == 0x20 { start += 1 }
  var dot = end
  var index = end - 1
  while index > start {
    if units[index] == 0x2e {
      dot = index
      break
    }
    index -= 1
  }
  func filtered(_ range: Range<Int>, _ limit: Int) -> [UInt8] {
    var out: [UInt8] = []
    for unit in units[range] where unit != 0x20 && unit != 0x2e {
      if out.count == limit { break }
      out.append(shortLegal(unit) ? UInt8(fatUpcaseTable[Int(unit)]) : 0x5f)
    }
    return out
  }
  var base = filtered(start..<dot, 8)
  if base.isEmpty { base = [0x5f] }
  let ext = dot < end ? filtered((dot + 1)..<end, 3) : []
  func made(_ stem: [UInt8], _ tail: [UInt8]) -> [UInt8] {
    var short = [UInt8](repeating: 0x20, count: 11)
    let kept = min(stem.count, 8 - tail.count)
    for offset in 0..<kept { short[offset] = stem[offset] }
    for (offset, byte) in tail.enumerated() { short[kept + offset] = byte }
    for (offset, byte) in ext.enumerated() { short[8 + offset] = byte }
    return short
  }
  func digits(_ value: Int) -> [UInt8] { Array(String(value).utf8) }
  for tail in 1...4 {
    let short = made(Array(base.prefix(6)), [0x7e] + digits(tail))
    if !taken.contains(short) { return short }
  }
  var hash: UInt32 = 2_166_136_261
  for unit in units { hash = (hash ^ UInt32(unit)) &* 16_777_619 }
  let hex = Array("0123456789ABCDEF".utf8)
  for attempt in 0..<4096 {
    let value = Int((hash &+ UInt32(attempt) &* 0x9e37) & 0xffff)
    let stem = Array(base.prefix(2)) + (0..<4).map { hex[(value >> (12 - 4 * $0)) & 15] }
    for tail in 1...9 {
      let short = made(stem, [0x7e] + digits(tail))
      if !taken.contains(short) { return short }
    }
  }
  for tail in 5...999_999 {
    let short = made(base, [0x7e] + digits(tail))
    if !taken.contains(short) { return short }
  }
  return nil
}

/// The checksum that ties long-name entries to their short entry.
func fatShortSum(_ short: ArraySlice<UInt8>) -> UInt8 {
  var sum: UInt8 = 0
  for byte in short { sum = ((sum & 1) << 7) &+ (sum >> 1) &+ byte }
  return sum
}

/// The name a short entry shows when no long name comes with it, as
/// UTF-16, nil for bytes no name may hold.
func fatShortUnits(_ entry: ArraySlice<UInt8>) -> [UInt16]? {
  let b = Array(entry.prefix(13))
  func part(_ range: Range<Int>, lowered: Bool) -> [UInt16]? {
    var end = range.upperBound
    while end > range.lowerBound, b[end - 1] == 0x20 { end -= 1 }
    var out: [UInt16] = []
    for index in range.lowerBound..<end {
      var byte = b[index]
      if index == 0 && byte == 0x05 { byte = 0xe5 }
      guard byte >= 0x20, byte != 0x7f else { return nil }
      if byte >= 0x80 {
        out.append(fatOemHigh[Int(byte) - 0x80])
      } else if lowered, byte >= 65, byte <= 90 {
        out.append(UInt16(byte) + 32)
      } else {
        out.append(UInt16(byte))
      }
    }
    return out
  }
  guard let base = part(0..<8, lowered: b[12] & 0x08 != 0), !base.isEmpty,
    let ext = part(8..<11, lowered: b[12] & 0x10 != 0)
  else { return nil }
  return ext.isEmpty ? base : base + [0x2e] + ext
}

/// The directory entries of a name: its long-name entries, last part
/// first, when `long` is set, then the short entry made from `template`
/// (32 bytes whose name and case flags are replaced).
func fatEntrySet(units: [UInt16], short: [UInt8], flags: UInt8, long: Bool, template: [UInt8])
  -> [UInt8]
{
  var out: [UInt8] = []
  if long {
    let parts = (units.count + 12) / 13
    let sum = fatShortSum(short[...])
    var padded = units
    if padded.count % 13 != 0 {
      padded.append(0)
      while padded.count % 13 != 0 { padded.append(0xffff) }
    }
    for part in stride(from: parts, through: 1, by: -1) {
      var entry = [UInt8](repeating: 0, count: 32)
      entry[0] = UInt8(part) | (part == parts ? 0x40 : 0)
      entry[11] = 0x0f
      entry[13] = sum
      let positions = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
      for (offset, position) in positions.enumerated() {
        let unit = padded[(part - 1) * 13 + offset]
        entry[position] = UInt8(unit & 0xff)
        entry[position + 1] = UInt8(unit >> 8)
      }
      out += entry
    }
  }
  var entry = template
  for index in 0..<11 { entry[index] = short[index] }
  if entry[0] == 0xe5 { entry[0] = 0x05 }
  entry[12] = long ? 0 : flags
  return out + entry
}

/// A date and time as directory entries store them: local time with no
/// zone, two-second steps and a count of hundredths beside them.
public struct FatStamp: Equatable, Sendable {
  public let date: UInt16, time: UInt16, hundredths: UInt8
  /// The first instant the format can state.
  public static let epoch = FatStamp(date: 0x21, time: 0, hundredths: 0)
  init(date: UInt16, time: UInt16, hundredths: UInt8) {
    self.date = date
    self.time = time
    self.hundredths = hundredths
  }
  public init?(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
    guard (1980...2107).contains(year), (1...12).contains(month), (1...31).contains(day),
      (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second)
    else { return nil }
    date = UInt16((year - 1980) << 9 | month << 5 | day)
    time = UInt16(hour << 11 | minute << 5 | second / 2)
    hundredths = UInt8(second % 2 * 100)
  }
  /// The stamp of a count of seconds since 1970, in the zone the count was
  /// taken in; instants the format cannot state become its nearest one.
  public init(secondsSince1970 seconds: Int64) {
    let clamped = min(max(seconds, 315_532_800), 4_354_819_199)
    let days = clamped / 86400, rest = Int(clamped % 86400)
    // Civil date from a day count (proleptic Gregorian calendar).
    let z = days + 719_468
    let era = z / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let day = Int(doy - (153 * mp + 2) / 5 + 1)
    let month = Int(mp < 10 ? mp + 3 : mp - 9)
    let year = Int(yoe + era * 400) + (month <= 2 ? 1 : 0)
    self.init(
      year: year, month: month, day: day, hour: rest / 3600, minute: rest / 60 % 60,
      second: rest % 60)!
  }
}
