/// Avalanche-mix a kernel-owned thread identity before exact-match bucket
/// selection. Sequential IDs are common in tests and early boot; mixing keeps
/// chained indexes independent of that allocation pattern without exposing a
/// caller-controllable hash key or adding allocation.
@inline(__always)
@_semantics("tarwin.context.any")
func mixedKernelThreadID(_ id: UInt64) -> UInt64 {
  var x = id
  x ^= x >> 33
  x = x &* 0xff51_afd7_ed55_8ccd
  x ^= x >> 33
  x = x &* 0xc4ce_b9fe_1a85_ec53
  x ^= x >> 33
  return x
}

/// Divide a 128-bit dividend by a nonzero divisor below 2^32 without a
/// compiler-runtime 128-bit division routine. The caller proves
/// `high < divisor`, so the quotient fits in UInt64. Freestanding Tarwin
/// images have no libcompiler-rt `__udivti3`; base-2^32 long division keeps
/// every machine operation inside a single UInt64.
@_semantics("tarwin.context.any")
func divideFullWidthBySmall(
  high: UInt64, low: UInt64, divisor: UInt64
) -> (quotient: UInt64, remainder: UInt64) {
  precondition(divisor != 0 && divisor <= 0xffff_ffff && high < divisor)
  var remainder: UInt64 = 0
  var quotient: UInt64 = 0
  @_semantics("tarwin.context.any")
  func step(_ limb: UInt64) {
    let dividend = (remainder << 32) | limb
    let digit = dividend / divisor
    remainder = dividend % divisor
    quotient = (quotient << 32) | digit
  }
  step(high >> 32)
  step(high & 0xffff_ffff)
  step(low >> 32)
  step(low & 0xffff_ffff)
  return (quotient, remainder)
}

/// Exact parts-per-billion ratio of `numerator / denominator` for a fraction
/// at most one. Deadline periods, utilization windows and work-interval
/// estimates are ordinarily far below eighteen seconds, so their product with
/// one billion fits UInt64 and takes one native-width division. Wider inputs
/// retain decimal long division: repeated addition avoids overflowing
/// `remainder * 10` at the full UInt64 time domain and never calls a widening
/// division runtime.
@_semantics("tarwin.context.any")
func fractionPpb(
  numerator: UInt64, denominator: UInt64, roundingUp: Bool
) -> UInt64 {
  if numerator == 0 || denominator == 0 || numerator > denominator { return 0 }
  if numerator == denominator { return 1_000_000_000 }
  if numerator <= .max / 1_000_000_000 {
    let product = numerator * 1_000_000_000
    let quotient = product / denominator
    return roundingUp && product - quotient * denominator != 0 ? quotient + 1 : quotient
  }
  var result: UInt64 = 0
  var remainder = numerator
  for _ in 0..<9 {
    let add = remainder
    var carry: UInt64 = 0
    remainder = 0
    for _ in 0..<10 {
      if remainder >= denominator - add {
        remainder -= denominator - add
        carry += 1
      } else {
        remainder += add
      }
    }
    result = result * 10 + carry
  }
  if roundingUp && remainder != 0 { result += 1 }
  return result
}

/// Add one UInt64 limb to a 128-bit accumulator. Failure changes nothing.
@inline(__always)
@_semantics("tarwin.context.any")
func addUInt64ToFullWidth(
  high: inout UInt64, low: inout UInt64, value: UInt64
) -> Bool {
  let (sum, carry) = low.addingReportingOverflow(value)
  if carry, high == .max { return false }
  low = sum
  if carry { high += 1 }
  return true
}

@inline(__always)
@_semantics("tarwin.context.any")
func compareFullWidth(
  _ leftHigh: UInt64, _ leftLow: UInt64,
  _ rightHigh: UInt64, _ rightLow: UInt64
) -> Int {
  if leftHigh != rightHigh { return leftHigh < rightHigh ? -1 : 1 }
  if leftLow != rightLow { return leftLow < rightLow ? -1 : 1 }
  return 0
}

/// Multiply a 128-bit value by a small positive factor, reporting overflow
/// beyond 128 bits. The factor is bounded by the ppb scale (below 2^30), so
/// splitting the wide input at its 64-bit limb boundary is exact.
@inline(__always)
@_semantics("tarwin.context.any")
func multiplyFullWidth128BySmall(
  high: UInt64, low: UInt64, factor: UInt64
) -> (high: UInt64, low: UInt64, overflow: Bool) {
  let lowProduct = low.multipliedFullWidth(by: factor)
  let highProduct = high.multipliedFullWidth(by: factor)
  let (middle, carry) = lowProduct.high.addingReportingOverflow(highProduct.low)
  return (
    high: middle, low: lowProduct.low,
    overflow: highProduct.high != 0 || carry)
}

/// Exact floor of `(numerator / denominator) * 1e9` where both inputs are
/// 128-bit aggregates and the fraction is at most one. Frequency utilization
/// windows can sum thousands of per-CPU UInt64 nanosecond values; reducing
/// them to 64 bits before division would either overflow or discard service.
/// The quotient needs only 30 bits, so binary search with exact 128-bit
/// products is bounded, allocation-free and requires no compiler-runtime
/// 128-bit division in a freestanding image.
@_semantics("tarwin.context.any")
func utilizationPpbFullWidth(
  numeratorHigh: UInt64, numeratorLow: UInt64,
  denominatorHigh: UInt64, denominatorLow: UInt64
) -> UInt32? {
  guard denominatorHigh != 0 || denominatorLow != 0,
    compareFullWidth(
      numeratorHigh, numeratorLow, denominatorHigh, denominatorLow) <= 0
  else { return nil }
  let scale: UInt64 = 1_000_000_000
  let scaled = multiplyFullWidth128BySmall(
    high: numeratorHigh, low: numeratorLow, factor: scale)
  guard !scaled.overflow else { return nil }

  var low: UInt32 = 0
  var high: UInt32 = 1_000_000_000
  while low < high {
    let middle = low + (high - low + 1) / 2
    let product = multiplyFullWidth128BySmall(
      high: denominatorHigh, low: denominatorLow, factor: UInt64(middle))
    // Overflow means this product is certainly above the scaled numerator:
    // the numerator is no greater than the denominator and its own scaling
    // already fit in 128 bits.
    if !product.overflow,
      compareFullWidth(product.high, product.low, scaled.high, scaled.low) <= 0
    {
      low = middle
    } else {
      high = middle - 1
    }
  }
  return low
}

/// Sum two limbs and a carry bit. When the first addition overflows, its
/// modulo sum is at most `UInt64.max - 1`, so adding the one carry bit cannot
/// produce a second carry. The returned carry is therefore exactly zero or
/// one even though it is represented as a UInt64 limb.
@inline(__always)
@usableFromInline
@_semantics("tarwin.context.any")
func sumWide192Limb(_ a: UInt64, _ b: UInt64, _ carry: UInt64) -> (
  sum: UInt64, carry: UInt64
) {
  let (partial, firstCarry) = a.addingReportingOverflow(b)
  let (sum, secondCarry) = partial.addingReportingOverflow(carry)
  return (sum, (firstCarry ? 1 : 0) + (secondCarry ? 1 : 0))
}

/// A 192-bit unsigned integer in 64-bit limbs. Capacity-weighted utilization
/// multiplies full-resolution nanosecond windows by parts-per-billion CPU
/// capacities and then by the ppb scale; 128 bits are not enough for the
/// exact worst case on a maximum-size machine. Freestanding kernel images
/// have no widening division runtime, so the final ratio is reconstructed in
/// thirty bounded multiply-and-compare steps.
public struct Wide192: Equatable {
  public var high = UInt64(0)
  public var middle = UInt64(0)
  public var low = UInt64(0)

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public var isZero: Bool { high == 0 && middle == 0 && low == 0 }

  @_semantics("tarwin.context.any")
  public init(high: UInt64, middle: UInt64, low: UInt64) {
    self.high = high
    self.middle = middle
    self.low = low
  }
}

@_semantics("tarwin.context.any")
public func compareWide192(_ left: Wide192, _ right: Wide192) -> Int {
  if left.high != right.high { return left.high < right.high ? -1 : 1 }
  if left.middle != right.middle { return left.middle < right.middle ? -1 : 1 }
  if left.low != right.low { return left.low < right.low ? -1 : 1 }
  return 0
}

extension Wide192 {
  /// Add `value * factor`. The product is at most 96 bits for a ppb factor;
  /// machine-size accumulation remains far below 192 bits, but overflow is
  /// still reported rather than truncated because the inputs are external
  /// accounting evidence.
  @inline(__always)
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func addProduct(value: UInt64, factor: UInt32) -> Bool {
    let product = value.multipliedFullWidth(by: UInt64(factor))
    let lowSum = sumWide192Limb(low, product.low, 0)
    low = lowSum.sum
    let middleSum = sumWide192Limb(middle, product.high, lowSum.carry)
    middle = middleSum.sum
    let highSum = sumWide192Limb(high, 0, middleSum.carry)
    high = highSum.sum
    return highSum.carry == 0
  }

  /// Multiply by a ppb-scale factor, reporting overflow beyond 192 bits.
  /// Splitting at the 64-bit limbs is the exact base-2^64 recurrence:
  /// limb zero of the result is the low product's low half, limb one is the
  /// low product's high half plus the middle product's low half, and so on.
  @inline(__always)
  @_semantics("tarwin.context.any")
  public func multiplied(by factor: UInt32) -> (value: Wide192, overflow: Bool) {
    let factor64 = UInt64(factor)
    let lowProduct = low.multipliedFullWidth(by: factor64)
    let middleProduct = middle.multipliedFullWidth(by: factor64)
    let highProduct = high.multipliedFullWidth(by: factor64)
    var result = Wide192()
    result.low = lowProduct.low
    let middleSum = sumWide192Limb(middleProduct.low, lowProduct.high, 0)
    result.middle = middleSum.sum
    let highSum = sumWide192Limb(highProduct.low, middleProduct.high, middleSum.carry)
    result.high = highSum.sum
    return (result, highProduct.high != 0 || highSum.carry != 0)
  }
}

/// Exact floor of `(numerator / denominator) * 1e9` for a fraction at most
/// one, where both inputs are 192-bit capacity-weighted aggregates. The
/// quotient is known to fit in thirty bits, so the binary search is
/// constant-work and uses only native-width multiplication limbs.
@_semantics("tarwin.context.any")
public func weightedUtilizationPpbWide192(numerator: Wide192, denominator: Wide192) -> UInt32? {
  guard !denominator.isZero, compareWide192(numerator, denominator) <= 0 else { return nil }
  let scaled = numerator.multiplied(by: 1_000_000_000)
  guard !scaled.overflow else { return nil }
  var low = UInt32(0)
  var high = UInt32(1_000_000_000)
  while low < high {
    let middle = low + (high - low + 1) / 2
    let product = denominator.multiplied(by: middle)
    // Overflow means this product is certainly above the scaled numerator:
    // the fraction is no greater than one and the scaled numerator already
    // fit the same 192-bit representation.
    if !product.overflow, compareWide192(product.value, scaled.value) <= 0 {
      low = middle
    } else {
      high = middle - 1
    }
  }
  return low
}
