// Runtime power, operating-point and restart-budget fuzz oracle (DeviceKit.md
// sections 8.5.4, 16.2, 16.5 and 20.4). Deterministic records boundary-encode
// monotonic-time distances, assertion latencies, operating-point populations,
// ceilings and restart scripts; every decision is compared with an independent
// transcription of the exact policy.

/// The deterministic power/lifecycle policy oracle. Family sessions, driver
/// calls, register writes, power-service policy and restart execution are
/// composition evidence; this target owns the pure selection and budget
/// decisions.
public struct DeviceKitPowerLifecycleFuzzTarget: Sendable {
  private static let recordBytes = 80
  private static let maximumRestartEvents = 6
  private static let maximumAssertions = 4
  private static let maximumOperatingPoints = 6

  public init() {}

  private enum Invariant {
    static let restartMismatch: UInt64 = 1
    static let runtimeStateMismatch: UInt64 = 2
    static let runtimeDecisionMismatch: UInt64 = 3
    static let operatingPointMismatch: UInt64 = 4
  }

  private enum Coverage {
    static let restartOperation: UInt64 = 0x10_0000
    static let runtimeOperation: UInt64 = 0x20_0000
    static let operatingPointOperation: UInt64 = 0x30_0000
    static let exhausted: UInt64 = 0x1_0000
    static let suspended: UInt64 = 0x2_0000
    static let ambiguous: UInt64 = 0x3_0000
  }

  private enum Coding {
    static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
      guard index >= 0, index < input.count else { return 0 }
      return input[index]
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

    /// Boundary-select an unsigned integer. Lower/upper edges, just outside
    /// them, all-ones and ordinary scaled values are adjacent mutations.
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

    static func edge32(_ raw: UInt32) -> UInt32 {
      switch raw & 0x0f {
      case 0: return 0
      case 1: return 1
      case 2: return 0xff
      case 3: return 0x100
      case 4: return UInt32.max - 1
      case 5: return UInt32.max
      case 6: return 0x8000_0000
      default: return raw % 65_536
      }
    }

    static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
      .violation(.invariant(invariant))
    }
  }

  // MARK: Restart oracle

  private static let oracleBackoff: [UInt64] = [0, 100, 1_000, 10_000]
  private static let oracleWindowMilliseconds: UInt64 = 600_000
  private static let oracleMaximumFailures = 5

  private static func restartDelta(_ selector: UInt8) -> UInt64 {
    switch selector % 12 {
    case 0: return 0
    case 1: return 1
    case 2: return 99
    case 3: return 100
    case 4: return 999
    case 5: return 1_000
    case 6: return 9_999
    case 7: return 10_000
    case 8: return 599_999
    case 9: return 600_000
    case 10: return 600_001
    default: return UInt64.max
    }
  }

  private static func oracleRestartVerdict(failures: [UInt64]) -> RestartVerdict {
    if failures.count >= oracleMaximumFailures { return .exhausted }
    let ordinal = failures.count - 1
    return .restart(afterMilliseconds: oracleBackoff[min(ordinal, oracleBackoff.count - 1)])
  }

  private static func executeRestart(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>, budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome? {
    var actual = RestartBudget()
    var oracleFailures: [UInt64] = []
    var now = Coding.edge64(
      Coding.uint64(input, at: base + 56), minimum: 0, maximum: 1_000_000)
    let count = 1 + Int(Coding.byte(input, at: base + 1) % UInt8(maximumRestartEvents))
    var sawExhausted = false

    for index in 0..<count {
      guard budget.consume() else { return .incomplete }
      let selector = Coding.byte(input, at: base + 8 + index * 2)
      if selector & 0x80 != 0 {
        actual.reset()
        oracleFailures.removeAll()
      }
      now &+= restartDelta(selector)

      oracleFailures = oracleFailures.filter { now &- $0 < oracleWindowMilliseconds }
      oracleFailures.append(now)
      let expected = oracleRestartVerdict(failures: oracleFailures)
      let verdict = actual.recordFailure(at: now)
      guard verdict == expected, actual.count == oracleFailures.count else {
        return Coding.violation(Invariant.restartMismatch)
      }
      if expected == .exhausted { sawExhausted = true }
    }
    coverage.insert(
      Coverage.restartOperation | UInt64(count) | (sawExhausted ? Coverage.exhausted : 0))
    return nil
  }

  // MARK: Runtime-power oracle

  private static func oracleDeepestState(assertions: [PowerAssertion]) -> NodePowerState {
    guard let strictest = assertions.map(\.maximumResumeLatencyMilliseconds).min() else {
      return .off
    }
    if strictest == 0 { return .on }
    if strictest <= 1 { return .idle }
    if strictest <= 10 { return .standby }
    return .off
  }

  private static func decodeAssertions(input: [UInt8], base: Int) -> [PowerAssertion] {
    let count = Int(Coding.byte(input, at: base + 11) % UInt8(maximumAssertions + 1))
    var assertions: [PowerAssertion] = []
    for index in 0..<count {
      let raw = Coding.uint64(input, at: base + 12 + index * 8)
      assertions.append(
        PowerAssertion(
          maximumResumeLatencyMilliseconds: Coding.edge64(raw, minimum: 0, maximum: 16)))
    }
    return assertions
  }

  private static func executeRuntimePower(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>, budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome? {
    let idleDelay = Coding.edge64(
      Coding.uint64(input, at: base + 2), minimum: 0, maximum: 10_000)
    let now = Coding.edge64(
      Coding.uint64(input, at: base + 48), minimum: 0, maximum: 1_000_000)
    let idleSince: UInt64?
    switch Coding.byte(input, at: base + 10) % 8 {
    case 0:
      idleSince = nil
    case 1:
      idleSince = now
    case 2:
      idleSince = now &- idleDelay
    case 3:
      idleSince = now &- (idleDelay == 0 ? 0 : idleDelay - 1)
    case 4:
      idleSince = now &- idleDelay &- 1
    case 5:
      idleSince = now &- idleDelay &+ 1
    case 6:
      idleSince = now &- UInt64.max
    default:
      idleSince = now &- (idleDelay / 2)
    }
    let assertions = decodeAssertions(input: input, base: base)
    for _ in assertions {
      guard budget.consume() else { return .incomplete }
    }

    let policy = RuntimePowerPolicy(idleDelayMilliseconds: idleDelay)
    let actualState = policy.deepestToleratedState(assertions: assertions)
    let expectedState = oracleDeepestState(assertions: assertions)
    guard actualState == expectedState else {
      return Coding.violation(Invariant.runtimeStateMismatch)
    }
    let actual = policy.evaluate(idleSince: idleSince, now: now, assertions: assertions)
    let expected: RuntimePowerDecision
    if idleSince == nil || now &- (idleSince ?? 0) < idleDelay {
      expected = .keepOn
    } else {
      expected = expectedState == .on ? .keepOn : .suspend(expectedState)
    }
    guard actual == expected else {
      return Coding.violation(Invariant.runtimeDecisionMismatch)
    }
    coverage.insert(
      Coverage.runtimeOperation
        | (actual == .keepOn ? 1 : 2)
        | (expectedState == .on ? 0 : Coverage.suspended))
    return nil
  }

  // MARK: Operating-point oracle

  private static func decodeOperatingPoints(input: [UInt8], base: Int) -> [OperatingPoint] {
    let count = Int(Coding.byte(input, at: base + 1) % UInt8(maximumOperatingPoints + 1))
    var points: [OperatingPoint] = []
    for index in 0..<count {
      let selector = Coding.byte(input, at: base + 8 + index * 2)
      let raw = Coding.uint32(input, at: base + 32 + index * 4)
      let level: UInt32
      switch selector % 8 {
      case 0: level = 0
      case 1: level = 1
      case 2: level = UInt32.max
      case 3: level = points.last?.level ?? 0
      case 4: level = 0x8000_0000
      case 5: level = raw % 16
      case 6: level = UInt32(index)
      default: level = Coding.edge32(raw)
      }
      points.append(OperatingPoint(level: level))
    }
    return points
  }

  private static func oracleSelectOperatingPoint(
    published: [OperatingPoint], policyCeiling: UInt32, thermalCap: UInt32
  ) -> OperatingPointSelection {
    guard !published.isEmpty else { return .noPublishedPoints }
    var levels = Set<UInt32>()
    for point in published where !levels.insert(point.level).inserted {
      return .ambiguousPublication
    }
    let ceiling = min(policyCeiling, thermalCap)
    let sorted = published.sorted { $0.level < $1.level }
    if let admissible = sorted.last(where: { $0.level <= ceiling }) {
      return .select(admissible)
    }
    return .select(sorted[0])
  }

  private static func executeOperatingPoint(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>, budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome? {
    let points = decodeOperatingPoints(input: input, base: base)
    for _ in points {
      guard budget.consume() else { return .incomplete }
    }
    let policyCeiling = Coding.edge32(Coding.uint32(input, at: base + 60))
    let thermalCap = Coding.edge32(Coding.uint32(input, at: base + 64))
    let actual = selectOperatingPoint(
      published: points, policyCeiling: policyCeiling, thermalCap: thermalCap)
    let expected = oracleSelectOperatingPoint(
      published: points, policyCeiling: policyCeiling, thermalCap: thermalCap)
    guard actual == expected else {
      return Coding.violation(Invariant.operatingPointMismatch)
    }
    coverage.insert(
      Coverage.operatingPointOperation
        | (expected == .ambiguousPublication ? Coverage.ambiguous : UInt64(points.count)))
    return nil
  }

  /// Execute one input. Every record, restart event, assertion and operating
  /// point consumes cooperative budget before use; incomplete execution is
  /// reported rather than passing partial work.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let outcome: DeviceKitFuzzOutcome?
      switch Coding.byte(input, at: base) % 3 {
      case 0:
        outcome = Self.executeRestart(input: input, base: base, coverage: &coverage, budget: &budget)
      case 1:
        outcome = Self.executeRuntimePower(
          input: input, base: base, coverage: &coverage, budget: &budget)
      default:
        outcome = Self.executeOperatingPoint(
          input: input, base: base, coverage: &coverage, budget: &budget)
      }
      if let outcome { return outcome }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one power/lifecycle campaign closure.
public func executeDeviceKitPowerLifecycleFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitPowerLifecycleFuzzTarget().execute(input: input, budget: &budget)
}
