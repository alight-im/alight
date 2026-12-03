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
/// become permission to access memory outside the requested extent.
@_semantics("tarwin.context.any")
public func alignedUp<T: FixedWidthInteger>(_ value: T, alignment: T) -> T? {
  guard alignment > 0, (alignment & (alignment - 1)) == 0 else { return nil }
  let mask = alignment - 1
  guard let sum = checkedSum(value, mask) else { return nil }
  return sum & ~mask
}

@_semantics("tarwin.context.any")
public func alignedDown<T: FixedWidthInteger>(_ value: T, alignment: T) -> T? {
  guard alignment > 0, (alignment & (alignment - 1)) == 0 else { return nil }
  return value & ~(alignment - 1)
}

@_semantics("tarwin.context.any")
public func quotientRoundedUp<T: FixedWidthInteger>(_ dividend: T, divisor: T) -> T? {
  guard divisor > 0, let sum = checkedSum(dividend, divisor - 1) else { return nil }
  return sum / divisor
}
