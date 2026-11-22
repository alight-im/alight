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
