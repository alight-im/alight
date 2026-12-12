/// Overflow-checked integer arithmetic for kernel sizing calculations.
@_semantics("tarwin.context.any")
public func checkedSum<T: FixedWidthInteger>(_ left: T, _ right: T) -> T? {
  let result = left.addingReportingOverflow(right)
  return result.overflow ? nil : result.partialValue
}

@_semantics("tarwin.context.any")
public func checkedDifference<T: FixedWidthInteger>(_ left: T, _ right: T) -> T? {
  let result = left.subtractingReportingOverflow(right)
  return result.overflow ? nil : result.partialValue
}

@_semantics("tarwin.context.any")
public func checkedProduct<T: FixedWidthInteger>(_ left: T, _ right: T) -> T? {
  let result = left.multipliedReportingOverflow(by: right)
  return result.overflow ? nil : result.partialValue
}

/// Round `value` up to a power-of-two alignment without letting wraparound
/// become permission to access memory outside the requested extent. Negative
/// input is not a size and is refused rather than rounded in two's-complement
/// arithmetic.
@_semantics("tarwin.context.any")
public func alignedUp<T: FixedWidthInteger>(_ value: T, alignment: T) -> T? {
  guard value >= 0, alignment > 0, (alignment & (alignment - 1)) == 0 else { return nil }
  let mask = alignment - 1
  guard let sum = checkedSum(value, mask) else { return nil }
  return sum & ~mask
}

/// Round a nonnegative size or offset down to a power-of-two alignment.
/// Negative input is outside the sizing domain and is refused.
@_semantics("tarwin.context.any")
public func alignedDown<T: FixedWidthInteger>(_ value: T, alignment: T) -> T? {
  guard value >= 0, alignment > 0, (alignment & (alignment - 1)) == 0 else { return nil }
  return value & ~(alignment - 1)
}

/// Divide a nonnegative size by a positive divisor, rounding up exactly.
/// The subtraction form is the same ceiling division for every positive
/// dividend and never wraps at the top of the integer width. In particular,
/// a representable ceiling such as `UInt64.max / 2` rounded up is not
/// confused with the unrepresentable addition `dividend + divisor - 1`.
@_semantics("tarwin.context.any")
public func quotientRoundedUp<T: FixedWidthInteger>(_ dividend: T, divisor: T) -> T? {
  guard dividend >= 0, divisor > 0 else { return nil }
  guard dividend != 0 else { return 0 }
  // `dividend` is positive here, so the subtraction cannot underflow even
  // for a signed type. Ceiling division of a positive dividend by a positive
  // divisor never exceeds the dividend itself, so the exact result is
  // representable even when the intermediate addition form would overflow.
  return (dividend - 1) / divisor + 1
}
