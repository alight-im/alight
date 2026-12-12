/// One exact relative-priority and requested-slice contract of a thread.
/// Tarwin §12.2 makes these values orthogonal to the QoS class: relative
/// priority −16 through +15 maps monotonically to scheduler weights 1
/// through 32, while the requested 1 ms through 20 ms slice is the real-time
/// length of one request. The default is priority zero with a 3 ms request.
///
/// `virtualSlice` is the scheduler's scaled virtual length of the request.
/// Its ceiling division is intentional: truncating would give a lower-weight
/// thread slightly more real service than it requested whenever the exact
/// quotient has a remainder. The inputs are small and bounded, so the
/// multiply-add cannot overflow on any supported architecture.
///
/// This type is execution-policy truth, not a system-call number or public
/// wire record. The scalar interface that exposes these values to user space
/// remains outside this package; kernel owners still need one canonical
/// validated representation so execution state and scheduler state cannot
/// each invent the section 12.2 domain.
public struct ThreadSchedulingContract: Equatable, Sendable {
  public static let minimumRelativePriority = -16
  public static let maximumRelativePriority = 15
  public static let minimumRequestedSlice: UInt64 = 1_000_000
  public static let maximumRequestedSlice: UInt64 = 20_000_000
  public static let defaultRequestedSlice: UInt64 = 3_000_000
  public static let baseWeight: UInt64 = 17

  public let relativePriority: Int
  public let requestedSlice: UInt64
  /// Scheduler weight in the closed one-through-32 domain. Zero relative
  /// priority has the base weight 17.
  public let weight: UInt64
  /// Virtual nanoseconds represented by `requestedSlice` at `weight`.
  public let virtualSlice: UInt64

  private init(uncheckedRelativePriority relativePriority: Int, requestedSlice: UInt64) {
    self.relativePriority = relativePriority
    self.requestedSlice = requestedSlice
    let weight = UInt64(relativePriority + 17)
    self.weight = weight
    virtualSlice = (requestedSlice * Self.baseWeight + weight - 1) / weight
  }

  /// The section 12.2 default: relative priority zero and a 3 ms requested
  /// slice. This is a value rather than a mutable global policy.
  public static var `default`: ThreadSchedulingContract {
    ThreadSchedulingContract(
      uncheckedRelativePriority: 0, requestedSlice: Self.defaultRequestedSlice)
  }

  private static func validationIssue(
    relativePriority: Int, requestedSlice: UInt64
  ) -> ThreadSchedulingIssue? {
    if relativePriority < minimumRelativePriority {
      return .priorityBelowMinimum(relativePriority)
    }
    if relativePriority > maximumRelativePriority {
      return .priorityAboveMaximum(relativePriority)
    }
    if requestedSlice < minimumRequestedSlice {
      return .sliceBelowMinimum(requestedSlice)
    }
    if requestedSlice > maximumRequestedSlice {
      return .sliceAboveMaximum(requestedSlice)
    }
    return nil
  }

  /// Validate one exact priority/slice pair. nil means either input is
  /// outside the closed section 12.2 domain; there are no clamped or
  /// implementation-chosen substitutes.
  public init?(relativePriority: Int, requestedSlice: UInt64) {
    guard Self.validationIssue(
      relativePriority: relativePriority, requestedSlice: requestedSlice) == nil
    else { return nil }
    self.init(
      uncheckedRelativePriority: relativePriority, requestedSlice: requestedSlice)
  }

  /// Classify one pair before object ownership, handle rights or scheduler
  /// state are consulted. Priority is assessed before slice so a caller
  /// receives the first malformed field in argument order.
  public static func assess(
    relativePriority: Int, requestedSlice: UInt64
  ) -> ThreadSchedulingAssessment {
    if let issue = validationIssue(
      relativePriority: relativePriority, requestedSlice: requestedSlice) {
      return .refused(issue)
    }
    return .valid(
      ThreadSchedulingContract(
        uncheckedRelativePriority: relativePriority, requestedSlice: requestedSlice))
  }
}

public enum ThreadSchedulingIssue: Equatable, Sendable {
  case priorityBelowMinimum(Int)
  case priorityAboveMaximum(Int)
  case sliceBelowMinimum(UInt64)
  case sliceAboveMaximum(UInt64)
}

public enum ThreadSchedulingAssessment: Equatable, Sendable {
  case valid(ThreadSchedulingContract)
  case refused(ThreadSchedulingIssue)
}
