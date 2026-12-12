/// Exact positive decimal measurements used when conformance scoring reaches
/// a budget boundary. The performance evidence format deliberately uses full
/// positional decimal notation rather than binary floating point or scientific
/// notation: every digit that fits the sealed one-row evidence record is part
/// of the exact rational value, and comparisons never round before a verdict.
///
/// The exact representation is `significand * 10^exponent` with the
/// significand stored as a positive arbitrary-precision decimal integer. This
/// is only a scoring representation inside the acceptance harness; target
/// adapters still write ordinary text rows and never share this type.
/// Maximum UTF-8 bytes of one positional measurement value in the sealed
/// measurement wire format. The row that carries it has separate bounded room
/// for machine, build, trial and unit binding.
let exactPositionalMeasurementMaximumBytes = 2048

struct ExactUnsignedInteger: Equatable {
  private static let base: UInt64 = 1_000_000_000
  /// Base-10^9 limbs, least significant first. The final limb is nonzero.
  private var limbs: [UInt64]

  static let zero = ExactUnsignedInteger(limbs: [0])
  static let one = ExactUnsignedInteger(limbs: [1])

  private init(limbs: [UInt64]) {
    self.limbs = limbs
    normalizeLimbs()
  }

  private mutating func normalizeLimbs() {
    while limbs.count > 1 && limbs.last == 0 { limbs.removeLast() }
  }

  var isZero: Bool { limbs.count == 1 && limbs[0] == 0 }

  init(decimalDigits digits: some Collection<UInt8>) {
    self = .zero
    for digit in digits {
      multiply(bySmall: 10)
      addSmall(UInt64(digit))
    }
  }

  mutating func addSmall(_ value: UInt64) {
    var carry = value
    var index = 0
    while carry != 0 {
      if index == limbs.count { limbs.append(0) }
      let sum = limbs[index] + carry
      limbs[index] = sum % Self.base
      carry = sum / Self.base
      index += 1
    }
  }

  mutating func multiply(bySmall value: UInt64) {
    guard value != 0 else {
      limbs = [0]
      return
    }
    var carry: UInt64 = 0
    for index in limbs.indices {
      let product = limbs[index] * value + carry
      limbs[index] = product % Self.base
      carry = product / Self.base
    }
    while carry != 0 {
      limbs.append(carry % Self.base)
      carry /= Self.base
    }
  }

  func dividing(bySmall divisor: UInt64) -> (quotient: ExactUnsignedInteger, remainder: UInt64) {
    var quotient = [UInt64](repeating: 0, count: limbs.count)
    var remainder: UInt64 = 0
    for index in limbs.indices.reversed() {
      let value = remainder * Self.base + limbs[index]
      quotient[index] = value / divisor
      remainder = value % divisor
    }
    return (ExactUnsignedInteger(limbs: quotient), remainder)
  }

  static func * (left: ExactUnsignedInteger, right: ExactUnsignedInteger) -> ExactUnsignedInteger {
    if left.isZero || right.isZero { return .zero }
    var result = [UInt64](repeating: 0, count: left.limbs.count + right.limbs.count)
    for leftIndex in left.limbs.indices {
      var carry: UInt64 = 0
      for rightIndex in right.limbs.indices {
        let position = leftIndex + rightIndex
        let value = result[position] + left.limbs[leftIndex] * right.limbs[rightIndex] + carry
        result[position] = value % base
        carry = value / base
      }
      var position = leftIndex + right.limbs.count
      while carry != 0 {
        if position == result.count { result.append(0) }
        let value = result[position] + carry
        result[position] = value % base
        carry = value / base
        position += 1
      }
    }
    return ExactUnsignedInteger(limbs: result)
  }

  func power(_ exponent: Int) -> ExactUnsignedInteger {
    var result = ExactUnsignedInteger.one
    var factor = self
    var remaining = exponent
    while remaining != 0 {
      if remaining & 1 != 0 { result = result * factor }
      remaining >>= 1
      if remaining != 0 { factor = factor * factor }
    }
    return result
  }

  /// Multiplies by a decimal power efficiently. Every block of nine zeroes is
  /// one zero limb in base 10^9, so even a measurement series spanning tens of
  /// thousands of decimal places does not need a digit-at-a-time shift loop.
  func multiplyingByPowerOfTen(_ exponent: Int) -> ExactUnsignedInteger {
    guard exponent > 0, !isZero else { return self }
    var result = self
    let wholeLimbs = exponent / 9
    if wholeLimbs != 0 {
      result.limbs.insert(contentsOf: repeatElement(0, count: wholeLimbs), at: 0)
    }
    let remainder = exponent % 9
    if remainder != 0 {
      var small: UInt64 = 1
      for _ in 0..<remainder { small *= 10 }
      result.multiply(bySmall: small)
    }
    return result
  }

  static func compare(_ left: ExactUnsignedInteger, _ right: ExactUnsignedInteger)
    -> ExactMeasurementOrdering
  {
    if left.limbs.count != right.limbs.count {
      return left.limbs.count < right.limbs.count ? .less : .greater
    }
    for index in left.limbs.indices.reversed() {
      if left.limbs[index] != right.limbs[index] {
        return left.limbs[index] < right.limbs[index] ? .less : .greater
      }
    }
    return .equal
  }
}

/// Ordering of two exact decimal products. This deliberately carries no
/// approximate magnitude: a verdict uses only the exact algebraic ordering.
enum ExactMeasurementOrdering: Equatable {
  case less, equal, greater
}

/// One positive decimal measurement as an exact significand and base-ten
/// exponent. Equality is mathematical representation equality after removing
/// insignificant trailing decimal zeroes.
struct ExactDecimalMeasurement: Equatable {
  private(set) var significand: ExactUnsignedInteger
  private(set) var exponent: Int

  static let one = ExactDecimalMeasurement(
    significand: .one, exponent: 0, normalize: false)

  private init(significand: ExactUnsignedInteger, exponent: Int, normalize: Bool) {
    self.significand = significand
    self.exponent = exponent
    if normalize { normalizeTrailingDecimalZeroes() }
  }

  init?(positionalDecimal text: String, allowZero: Bool = false) {
    guard !text.isEmpty, text.utf8.count <= exactPositionalMeasurementMaximumBytes else { return nil }
    var integerDigits: [UInt8] = []
    var fractionDigits: [UInt8] = []
    var inFraction = false
    var sawDecimalPoint = false
    for byte in text.utf8 {
      if byte == 46 {
        guard !sawDecimalPoint else { return nil }
        sawDecimalPoint = true
        inFraction = true
      } else if (48...57).contains(byte) {
        if inFraction { fractionDigits.append(byte - 48) } else { integerDigits.append(byte - 48) }
      } else {
        return nil
      }
    }
    guard !integerDigits.isEmpty || !fractionDigits.isEmpty else { return nil }
    let digits = integerDigits + fractionDigits
    significand = ExactUnsignedInteger(decimalDigits: digits)
    exponent = -fractionDigits.count
    if significand.isZero {
      guard allowZero else { return nil }
      exponent = 0
    } else {
      normalizeTrailingDecimalZeroes()
    }
  }

  private mutating func normalizeTrailingDecimalZeroes() {
    while true {
      let division = significand.dividing(bySmall: 10)
      guard division.remainder == 0, !division.quotient.isZero else { return }
      significand = division.quotient
      exponent += 1
    }
  }

  static func * (left: ExactDecimalMeasurement, right: ExactDecimalMeasurement)
    -> ExactDecimalMeasurement
  {
    ExactDecimalMeasurement(
      significand: left.significand * right.significand,
      exponent: left.exponent + right.exponent, normalize: true)
  }

  func power(_ exponent: Int) -> ExactDecimalMeasurement {
    ExactDecimalMeasurement(
      significand: significand.power(exponent), exponent: self.exponent * exponent,
      normalize: true)
  }

  static func compare(_ left: ExactDecimalMeasurement, _ right: ExactDecimalMeasurement)
    -> ExactMeasurementOrdering
  {
    if left.exponent == right.exponent {
      return ExactUnsignedInteger.compare(left.significand, right.significand)
    }
    if left.exponent > right.exponent {
      return ExactUnsignedInteger.compare(
        left.significand.multiplyingByPowerOfTen(left.exponent - right.exponent),
        right.significand)
    }
    return ExactUnsignedInteger.compare(
      left.significand,
      right.significand.multiplyingByPowerOfTen(right.exponent - left.exponent))
  }
}

/// Whether an exact positional measurement is mathematically one small
/// integer. Normalization removes every trailing decimal zero from the
/// significand, so a negative exponent remaining here means the value has a
/// fractional part and cannot equal a nanosecond figure emitted by a target
/// capture. The comparison itself remains exact; it does not convert either
/// side through host floating point or a fixed-width integer representation
/// of the measurement.
func exactDecimalMeasurementEqualsUInt64(
  _ measurement: ExactDecimalMeasurement, _ value: UInt64
) -> Bool {
  exactDecimalMeasurementEqualsUInt64Quotient(measurement, numerator: value, denominator: 1)
}

private func exactUnsignedInteger(_ value: UInt64) -> ExactUnsignedInteger {
  ExactUnsignedInteger(decimalDigits: String(value).utf8.map { $0 - 48 })
}

/// Whether an exact positional measurement is mathematically the quotient of
/// two target integers. The comparison cross-multiplies the decimal's exact
/// significand by the denominator and scales the side with the nonnegative
/// decimal exponent, so a fractional nanosecond measurement neither rounds
/// through floating point nor widens into a lossy fixed-width host type.
func exactDecimalMeasurementEqualsUInt64Quotient(
  _ measurement: ExactDecimalMeasurement, numerator: UInt64, denominator: UInt64
) -> Bool {
  guard denominator != 0 else { return false }
  let numeratorInteger = exactUnsignedInteger(numerator)
  let denominatorInteger = exactUnsignedInteger(denominator)
  let scaledSignificand = measurement.significand * denominatorInteger
  if measurement.exponent >= 0 {
    return ExactUnsignedInteger.compare(
      scaledSignificand.multiplyingByPowerOfTen(measurement.exponent), numeratorInteger) == .equal
  }
  return ExactUnsignedInteger.compare(
    scaledSignificand,
    numeratorInteger.multiplyingByPowerOfTen(-measurement.exponent)) == .equal
}

/// Parses the exact positive positional decimal accepted in a measurement
/// row. Exponents, signs, whitespace, grouping characters, zero, NaN and
/// infinities are not evidence values. Rejecting exponent notation is a wire
/// hygiene rule as well as an implementation rule: an adapter must report the
/// measured positional value rather than a rounded scientific rendering.
func exactPositiveMeasurement(_ text: String) -> ExactDecimalMeasurement? {
  ExactDecimalMeasurement(positionalDecimal: text)
}

/// Parses an exact nonnegative positional decimal. Zero is meaningful for a
/// hard-latency worst-case trace (no violating section was observed), while
/// performance measurements continue to use the strictly positive parser
/// above. Scientific notation, signs, grouping characters and rounded host
/// floating-point spellings remain outside the wire vocabulary.
func exactNonnegativeMeasurement(_ text: String) -> ExactDecimalMeasurement? {
  ExactDecimalMeasurement(positionalDecimal: text, allowZero: true)
}

/// The exact product of the ten measurements in one geometric-mean series.
/// The tenth root itself is generally irrational, so conformance scoring keeps
/// this tenth-power form rather than producing an approximate host decimal.
func exactMeasurementProduct(_ values: [ExactDecimalMeasurement]) -> ExactDecimalMeasurement? {
  guard values.count == 10 else { return nil }
  var product = ExactDecimalMeasurement.one
  for value in values { product = product * value }
  return product
}

/// Compares the tenth power of a measured geometric mean with the tenth power
/// of its allowed threshold. Comparing tenth powers is algebraically identical
/// to comparing positive tenth roots, and it avoids every irrational or
/// rounded root. For a comparative budget the threshold product is
/// `baselineProduct * limit^10`; for an absolute budget the baseline product
/// is one.
func exactPerformanceComparison(
  measured: [ExactDecimalMeasurement], baseline: [ExactDecimalMeasurement], budget: Budget
) -> ExactMeasurementOrdering? {
  guard let measuredProduct = exactMeasurementProduct(measured),
    let baselineProduct = exactMeasurementProduct(baseline),
    let limit = exactPositiveMeasurement(budget.limitText)
  else { return nil }
  let threshold = baselineProduct * limit.power(10)
  return ExactDecimalMeasurement.compare(measuredProduct, threshold)
}

