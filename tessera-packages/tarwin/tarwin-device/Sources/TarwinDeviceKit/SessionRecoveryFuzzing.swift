// Family-session recovery fuzz oracle (DeviceKit.md sections 8.5.3 and
// 20.4). Deterministic records boundary-encode recovery plans, endpoint
// generations, exact/stale answer identity and connect/restore/overrun
// outcomes. Every state transition and emitted effect is compared with an
// independent transcription of transparent session recovery.

/// The deterministic family-session recovery oracle. Endpoint transports,
/// family wire protocols, application queues and driver replacement are
/// composition evidence; this target owns plan validation, generation
/// identity, ordering and exactly-once gap/resume effects.
public struct DeviceKitSessionRecoveryFuzzTarget: Sendable {
  /// One deterministic scenario. Bytes 0...7 select plan shape, 8...23 typed
  /// item kinds and identifier selectors, 24...55 item integer evidence,
  /// 56...91 six event descriptors and 92...95 initial-generation evidence.
  /// Missing bytes decode as zero, so truncation is ordinary input rather
  /// than a decoder error.
  private static let recordBytes = 96
  private static let maximumSteps = 4
  private static let maximumEvents = 6

  public init() {}

  private enum Invariant {
    static let planMismatch: UInt64 = 1
    static let initialGenerationMismatch: UInt64 = 2
    static let actionMismatch: UInt64 = 3
    static let visibilityMismatch: UInt64 = 4
  }

  private enum Coverage {
    static let invalidPlan: UInt64 = 0x1_0000
    static let zeroInitialGeneration: UInt64 = 0x2_0000
    static let emptyAnswer: UInt64 = 0x4_0000
    static let closeEndpoint: UInt64 = 0x10_0000
    static let connectEndpoint: UInt64 = 0x20_0000
    static let restore: UInt64 = 0x30_0000
    static let restartRequest: UInt64 = 0x40_0000
    static let overrun: UInt64 = 0x50_0000
    static let resume: UInt64 = 0x60_0000
    static let deviceRemoved: UInt64 = 0x70_0000
  }

  private enum Coding {
    static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
      guard index >= 0, index < input.count else { return 0 }
      return input[index]
    }

    static func uint64(_ input: [UInt8], at index: Int) -> UInt64 {
      var value: UInt64 = 0
      for offset in 0..<8 {
        value |= UInt64(byte(input, at: index + offset)) << UInt64(offset * 8)
      }
      return value
    }

    /// Boundary-select a small generation or identifier. Zero, one, edge
    /// adjacency, all-ones and ordinary values are adjacent mutations.
    static func edge64(_ raw: UInt64, maximum: UInt64) -> UInt64 {
      switch raw & 0x0f {
      case 0: return 0
      case 1: return 1
      case 2: return maximum == 0 ? 0 : maximum - 1
      case 3: return maximum
      case 4: return maximum == UInt64.max ? UInt64.max : maximum + 1
      case 5: return UInt64.max
      case 6: return UInt64.max - 1
      default:
        guard maximum != 0 else { return 0 }
        return raw % (maximum + 1)
      }
    }

    static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
      .violation(.invariant(invariant))
    }
  }

  // MARK: Plan transcription

  private static func decodeItem(input: [UInt8], base: Int, index: Int) -> FamilySessionItem {
    let descriptor = base + 8 + index * 4
    let identifierRaw = Coding.uint64(input, at: base + 32 + index * 8)
    let selector = Coding.byte(input, at: descriptor + 1)
    let identifier: UInt64
    switch selector % 10 {
    case 0: identifier = 0
    case 1: identifier = 1
    case 2: identifier = 2
    case 3: identifier = UInt64.max
    case 4: identifier = UInt64(index + 1)
    case 5: identifier = UInt64(index)
    case 6: identifier = Coding.edge64(identifierRaw, maximum: 3)
    case 7: identifier = 4
    default: identifier = 1 + identifierRaw % 8
    }

    switch Coding.byte(input, at: descriptor) % 3 {
    case 0: return .streamFormat(identifier)
    case 1: return .openHandle(identifier)
    default: return .subscription(identifier)
    }
  }

  private static func decodeSteps(input: [UInt8], base: Int) -> [FamilySessionItem] {
    let count = Int(Coding.byte(input, at: base) % UInt8(maximumSteps + 1))
    var steps: [FamilySessionItem] = []
    for index in 0..<count {
      steps.append(decodeItem(input: input, base: base, index: index))
    }
    return steps
  }

  private static func decodeGapStreams(
    input: [UInt8], base: Int, steps: [FamilySessionItem]
  ) -> [UInt64] {
    let streams = steps.compactMap(\.stream)
    guard let first = streams.first else { return [] }
    switch Coding.byte(input, at: base + 1) % 10 {
    case 0:
      return []
    case 1:
      return streams
    case 2:
      return [first]
    case 3:
      return [first, first]
    case 4:
      return [first &+ 0x40]
    case 5:
      return [0]
    case 6:
      return Array(streams.reversed())
    case 7:
      return Array(streams.dropFirst())
    default:
      return streams.count > 1 ? [streams[1]] : []
    }
  }

  /// Independent validation of the recovery-plan contract: step identity
  /// belongs to the whole typed item, gap evidence must name a real nonzero
  /// stream exactly once, and publication order of gaps is canonical.
  private static func oraclePlanIsValid(
    steps: [FamilySessionItem], gapStreams: [UInt64]
  ) -> Bool {
    var seen = Set<FamilySessionItem>()
    var streams = Set<UInt64>()
    for step in steps {
      guard step.identifier != 0, seen.insert(step).inserted else { return false }
      if let stream = step.stream { streams.insert(stream) }
    }
    var gaps = Set<UInt64>()
    for stream in gapStreams {
      guard stream != 0, streams.contains(stream), gaps.insert(stream).inserted else {
        return false
      }
    }
    return true
  }

  // MARK: Independent recovery transcription

  private enum OracleState: Equatable, Sendable {
    case running(UInt64)
    case awaitingReplacement(UInt64)
    case connecting(UInt64)
    case restoring(UInt64)
    case signaling(UInt64)
    case removed
  }

  private struct OracleRecovery: Equatable, Sendable {
    private var state: OracleState
    private var plan: FamilySessionRecoveryPlan
    private var stepIndex = 0
    private var gapIndex = 0

    init?(generation: UInt64) {
      guard generation != 0 else { return nil }
      state = .running(generation)
      plan = FamilySessionRecoveryPlan(steps: [], gapStreams: [])!
    }

    var isRunning: Bool {
      if case .running = state { return true }
      return false
    }

    var isRemoved: Bool { state == .removed }

    var activeGeneration: UInt64? {
      switch state {
      case .running(let generation), .connecting(let generation),
        .restoring(let generation), .signaling(let generation):
        generation
      case .awaitingReplacement, .removed:
        nil
      }
    }

    var awaitingGeneration: UInt64? {
      guard case .awaitingReplacement(let failed) = state else { return nil }
      return failed
    }

    var currentRestoreItem: FamilySessionItem? {
      guard case .restoring = state, stepIndex < plan.steps.count else { return nil }
      return plan.steps[stepIndex]
    }

    var currentGapStream: UInt64? {
      guard case .signaling = state, gapIndex < plan.gapStreams.count else { return nil }
      return plan.gapStreams[gapIndex]
    }

    private mutating func clearPlan() {
      plan = FamilySessionRecoveryPlan(steps: [], gapStreams: [])!
      stepIndex = 0
      gapIndex = 0
    }

    mutating func driverFailed(generation: UInt64) -> [FamilySessionRecoveryAction] {
      guard activeGeneration == generation else { return [] }
      state = .awaitingReplacement(generation)
      clearPlan()
      return [.closeEndpoint(generation: generation)]
    }

    mutating func replacementAvailable(
      generation: UInt64, plan replacement: FamilySessionRecoveryPlan
    ) -> [FamilySessionRecoveryAction] {
      guard case .awaitingReplacement(let failed) = state,
        generation != 0, generation > failed
      else { return [] }
      plan = replacement
      stepIndex = 0
      gapIndex = 0
      state = .connecting(generation)
      return [.connectEndpoint(generation: generation)]
    }

    private mutating func rejectReplacement(
      generation: UInt64, closeEndpoint: Bool
    ) -> [FamilySessionRecoveryAction] {
      state = .awaitingReplacement(generation)
      clearPlan()
      var actions: [FamilySessionRecoveryAction] = []
      if closeEndpoint { actions.append(.closeEndpoint(generation: generation)) }
      actions.append(.requestDriverRestart(generation: generation))
      return actions
    }

    private mutating func nextAction(generation: UInt64) -> [FamilySessionRecoveryAction] {
      if stepIndex < plan.steps.count {
        state = .restoring(generation)
        return [.restore(item: plan.steps[stepIndex], generation: generation)]
      }
      if gapIndex < plan.gapStreams.count {
        state = .signaling(generation)
        return [.signalOverrun(stream: plan.gapStreams[gapIndex], generation: generation)]
      }
      state = .running(generation)
      return [.resumeSession(generation: generation)]
    }

    mutating func connectFinished(
      generation: UInt64, result: FamilySessionStepResult
    ) -> [FamilySessionRecoveryAction] {
      guard state == .connecting(generation) else { return [] }
      switch result {
      case .success:
        return nextAction(generation: generation)
      case .uncertain:
        return [.connectEndpoint(generation: generation)]
      case .rejected:
        return rejectReplacement(generation: generation, closeEndpoint: false)
      }
    }

    mutating func restoreFinished(
      item: FamilySessionItem, generation: UInt64, result: FamilySessionStepResult
    ) -> [FamilySessionRecoveryAction] {
      guard state == .restoring(generation), stepIndex < plan.steps.count,
        plan.steps[stepIndex] == item
      else { return [] }
      switch result {
      case .success:
        stepIndex += 1
        return nextAction(generation: generation)
      case .uncertain:
        return [.restore(item: item, generation: generation)]
      case .rejected:
        return rejectReplacement(generation: generation, closeEndpoint: true)
      }
    }

    mutating func overrunSignaled(
      stream: UInt64, generation: UInt64, delivered: Bool
    ) -> [FamilySessionRecoveryAction] {
      guard state == .signaling(generation), gapIndex < plan.gapStreams.count,
        plan.gapStreams[gapIndex] == stream
      else { return [] }
      guard delivered else { return [.signalOverrun(stream: stream, generation: generation)] }
      gapIndex += 1
      return nextAction(generation: generation)
    }

    mutating func deviceRemoved() -> [FamilySessionRecoveryAction] {
      guard state != .removed else { return [] }
      let generation = activeGeneration
      state = .removed
      clearPlan()
      var actions: [FamilySessionRecoveryAction] = []
      if let generation { actions.append(.closeEndpoint(generation: generation)) }
      actions.append(.reportDeviceRemoved)
      return actions
    }
  }

  // MARK: Script execution

  private static func stepResult(_ selector: UInt8) -> FamilySessionStepResult {
    switch selector % 3 {
    case 0: return .success
    case 1: return .uncertain
    default: return .rejected
    }
  }

  private static func mismatchedItem(_ item: FamilySessionItem?) -> FamilySessionItem {
    guard let item else { return .openHandle(0xffff) }
    switch item {
    case .streamFormat(let id): return .openHandle(id &+ 1)
    case .openHandle(let id): return .subscription(id &+ 1)
    case .subscription(let id): return .streamFormat(id &+ 1)
    }
  }

  private static func generation(
    oracle: OracleRecovery, mode: UInt8, salt: UInt64, replacement: Bool
  ) -> UInt64 {
    let exact: UInt64
    if replacement {
      exact = (oracle.awaitingGeneration ?? oracle.activeGeneration ?? 1) &+ 1
    } else {
      exact = oracle.activeGeneration ?? oracle.awaitingGeneration ?? 1
    }
    switch mode % 6 {
    case 0: return exact
    case 1: return exact == 0 ? 0 : exact - 1
    case 2: return exact &+ 1
    case 3: return 0
    case 4: return UInt64.max
    default: return 1 + salt % 5
    }
  }

  private static func replacementPlan(
    original: FamilySessionRecoveryPlan, selector: UInt8
  ) -> FamilySessionRecoveryPlan {
    switch selector % 4 {
    case 0:
      return original
    case 1:
      return FamilySessionRecoveryPlan(
        steps: Array(original.steps.reversed()), gapStreams: original.gapStreams) ?? original
    case 2:
      return FamilySessionRecoveryPlan(
        steps: [.streamFormat(0x51), .openHandle(0x52)], gapStreams: [0x51]) ?? original
    default:
      return FamilySessionRecoveryPlan(steps: [], gapStreams: []) ?? original
    }
  }

  private static func recordCoverage(
    _ actions: [FamilySessionRecoveryAction], coverage: inout Set<UInt64>
  ) {
    if actions.isEmpty {
      coverage.insert(Coverage.emptyAnswer)
      return
    }
    for action in actions {
      switch action {
      case .closeEndpoint:
        coverage.insert(Coverage.closeEndpoint)
      case .connectEndpoint:
        coverage.insert(Coverage.connectEndpoint)
      case .restore(let item, _):
        let kind: UInt64
        switch item {
        case .streamFormat: kind = 1
        case .openHandle: kind = 2
        case .subscription: kind = 3
        }
        coverage.insert(Coverage.restore | kind)
      case .requestDriverRestart:
        coverage.insert(Coverage.restartRequest)
      case .signalOverrun:
        coverage.insert(Coverage.overrun)
      case .resumeSession:
        coverage.insert(Coverage.resume)
      case .reportDeviceRemoved:
        coverage.insert(Coverage.deviceRemoved)
      }
    }
  }

  private static func executeValidPlan(
    input: [UInt8], base: Int, plan: FamilySessionRecoveryPlan, initialGeneration: UInt64,
    coverage: inout Set<UInt64>, budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome? {
    guard var actual = FamilySessionRecovery(currentGeneration: initialGeneration),
      var oracle = OracleRecovery(generation: initialGeneration)
    else { return Coding.violation(Invariant.initialGenerationMismatch) }

    for event in 0..<maximumEvents {
      guard budget.consume() else { return .incomplete }
      let descriptor = base + 56 + event * 6
      let kind = Coding.byte(input, at: descriptor)
      let mode = Coding.byte(input, at: descriptor + 1)
      let result = stepResult(Coding.byte(input, at: descriptor + 2))
      let salt = Coding.uint64(input, at: descriptor + 3)
      let actualActions: [FamilySessionRecoveryAction]
      let oracleActions: [FamilySessionRecoveryAction]

      switch kind % 8 {
      case 0:
        let generation = generation(oracle: oracle, mode: mode, salt: salt, replacement: false)
        actualActions = actual.driverFailed(generation: generation)
        oracleActions = oracle.driverFailed(generation: generation)
      case 1:
        let generation = generation(oracle: oracle, mode: mode, salt: salt, replacement: true)
        let replacement = replacementPlan(
          original: plan, selector: Coding.byte(input, at: descriptor + 4))
        actualActions = actual.replacementAvailable(generation: generation, plan: replacement)
        oracleActions = oracle.replacementAvailable(generation: generation, plan: replacement)
      case 2:
        let generation = generation(oracle: oracle, mode: mode, salt: salt, replacement: false)
        actualActions = actual.connectFinished(generation: generation, result: result)
        oracleActions = oracle.connectFinished(generation: generation, result: result)
      case 3:
        let generation = generation(oracle: oracle, mode: mode, salt: salt, replacement: false)
        let item: FamilySessionItem
        if mode % 5 == 4 {
          item = mismatchedItem(oracle.currentRestoreItem)
        } else {
          item = oracle.currentRestoreItem ?? .openHandle(0x53)
        }
        actualActions = actual.restoreFinished(item: item, generation: generation, result: result)
        oracleActions = oracle.restoreFinished(item: item, generation: generation, result: result)
      case 4:
        let generation = generation(oracle: oracle, mode: mode, salt: salt, replacement: false)
        let current = oracle.currentGapStream
        let stream = mode % 5 == 4 ? (current ?? 0x54) &+ 1 : (current ?? 0x54)
        let delivered = Coding.byte(input, at: descriptor + 4) & 1 != 0
        actualActions = actual.overrunSignaled(
          stream: stream, generation: generation, delivered: delivered)
        oracleActions = oracle.overrunSignaled(
          stream: stream, generation: generation, delivered: delivered)
      case 5:
        actualActions = actual.deviceRemoved()
        oracleActions = oracle.deviceRemoved()
      case 6:
        // Deliberately foreign connect evidence: zero, all-ones and future
        // generations must never advance recovery.
        let foreign = [0, UInt64.max, (oracle.activeGeneration ?? 1) &+ 2][Int(mode % 3)]
        actualActions = actual.connectFinished(generation: foreign, result: result)
        oracleActions = oracle.connectFinished(generation: foreign, result: result)
      default:
        // Deliberately mismatched restoration evidence.
        let generation = generation(oracle: oracle, mode: mode, salt: salt, replacement: false)
        let item = mismatchedItem(oracle.currentRestoreItem)
        actualActions = actual.restoreFinished(item: item, generation: generation, result: result)
        oracleActions = oracle.restoreFinished(item: item, generation: generation, result: result)
      }

      guard actualActions == oracleActions else {
        return Coding.violation(Invariant.actionMismatch)
      }
      guard actual.isRunning == oracle.isRunning, actual.isRemoved == oracle.isRemoved else {
        return Coding.violation(Invariant.visibilityMismatch)
      }
      recordCoverage(actualActions, coverage: &coverage)
    }
    return nil
  }

  /// Execute one input. Every record and scripted event consumes cooperative
  /// budget before use; incomplete execution is reported rather than passing
  /// partial work.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let steps = Self.decodeSteps(input: input, base: base)
      let gaps = Self.decodeGapStreams(input: input, base: base, steps: steps)
      for _ in steps {
        guard budget.consume() else { return .incomplete }
      }

      let expectedValid = Self.oraclePlanIsValid(steps: steps, gapStreams: gaps)
      let actualPlan = FamilySessionRecoveryPlan(steps: steps, gapStreams: gaps)
      guard (actualPlan != nil) == expectedValid else {
        return Coding.violation(Invariant.planMismatch)
      }
      guard let plan = actualPlan else {
        coverage.insert(Coverage.invalidPlan)
        continue
      }
      guard plan.steps == steps, plan.gapStreams == gaps.sorted() else {
        return Coding.violation(Invariant.planMismatch)
      }

      let initialRaw = Coding.edge64(Coding.uint64(input, at: base + 92), maximum: 8)
      if initialRaw == 0 {
        guard FamilySessionRecovery(currentGeneration: 0) == nil else {
          return Coding.violation(Invariant.initialGenerationMismatch)
        }
        coverage.insert(Coverage.zeroInitialGeneration)
      }
      let initialGeneration = initialRaw == 0 ? 1 : initialRaw
      if let outcome = Self.executeValidPlan(
        input: input, base: base, plan: plan, initialGeneration: initialGeneration,
        coverage: &coverage, budget: &budget)
      {
        return outcome
      }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one family-session recovery campaign
/// closure.
public func executeDeviceKitSessionRecoveryFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitSessionRecoveryFuzzTarget().execute(input: input, budget: &budget)
}
