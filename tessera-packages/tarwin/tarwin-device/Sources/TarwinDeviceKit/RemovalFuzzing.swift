// Hardware-removal execution fuzz oracle (DeviceKit.md sections 8.7 and
// 20.4). Deterministic records boundary-encode independent subtree shape,
// orderly/surprise scripts, overlapping removal evidence, exact or foreign
// asynchronous generations, transport retry, driver-visible failure text and
// completion order. Every emitted call and advance is compared with an
// independent transcription of the removal machines.

/// The deterministic hardware-removal oracle. Driver transport, kernel
/// completion of device requests, process teardown, registry mutation and
/// publication remain composition evidence; this target owns serialized
/// subtree execution, exact retry/completion identity, independent-subtree
/// concurrency, failure recording and batch-wide completion ownership.
public struct DeviceKitRemovalFuzzTarget: Sendable {
  /// One deterministic scenario. Bytes 0...15 select the removal population,
  /// ordering and failure-text shape. Eight ten-byte event descriptors occupy
  /// bytes 16...95; bytes 96...111 are further integer evidence for those
  /// events. Missing bytes decode as zero.
  private static let recordBytes = 112
  private static let maximumEvents = 8
  private static let eventBase = 16
  private static let eventStride = 10

  public init() {}

  private enum Invariant {
    static let admissionMismatch: UInt64 = 1
    static let singleEffectMismatch: UInt64 = 2
    static let batchEffectMismatch: UInt64 = 3
    static let singleStateMismatch: UInt64 = 4
    static let batchStateMismatch: UInt64 = 5
  }

  private enum Coverage {
    static let emptyBatch: UInt64 = 0x1_0000
    static let invalidBatch: UInt64 = 0x2_0000
    static let singleMachine: UInt64 = 0x4_0000
    static let startEffect: UInt64 = 0x8_0000
    static let retryEffect: UInt64 = 0x10_0000
    static let completionEffect: UInt64 = 0x20_0000
    static let foreignEvidence: UInt64 = 0x40_0000
    static let driverFailure: UInt64 = 0x80_0000
    static let singleFinished: UInt64 = 0x100_0000
    static let batchFinished: UInt64 = 0x200_0000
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

    static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
      .violation(.invariant(invariant))
    }
  }

  // MARK: Input decoding

  private static func auxiliaryOffset(recordBase: Int, event: Int) -> Int {
    recordBase + 96 + event
  }

  private static func root(plan: Int, selector: UInt8) -> UInt64 {
    switch selector % 6 {
    case 0: return 10 + UInt64(plan * 32)
    case 1: return 1 + UInt64(plan * 16)
    case 2: return UInt64.max - 128 + UInt64(plan * 16)
    case 3: return 0xffff_ffff + UInt64(plan * 16)
    case 4: return UInt64(plan * 16)
    default: return 1_000_000 + UInt64(plan * 32)
    }
  }

  /// Decode one syntactically ordinary provider-plane script. The target
  /// does not infer ancestry here: reconciliation owns that composition.
  /// What matters to these machines is the exact ordered sequence and the
  /// node identities used by overlapping-plan admission.
  private static func plan(
    input: [UInt8], recordBase: Int, index: Int, forcedOverlapWith first: UInt64?
  ) -> HardwareRemovalPlan {
    let shape = Coding.byte(input, at: recordBase + 1 + index * 2)
    let flavor = Coding.byte(input, at: recordBase + 2 + index * 2)
    let length = Int(shape % 4)
    var root = Self.root(plan: index, selector: flavor)
    if let first, flavor & 1 != 0 { root = first }
    var nodes: [UInt64] = []
    for position in 0..<length {
      if position == length - 1 {
        nodes.append(root)
      } else {
        nodes.append(1_000 + UInt64(index * 64 + position))
      }
    }
    if let first, flavor & 2 != 0, !nodes.isEmpty {
      nodes[0] = first
    }
    let ordering: RemovalOrdering = shape & 8 == 0 ? .orderly : .surprise
    let script: [RemovalStep]
    switch ordering {
    case .orderly:
      script = nodes.map { .prepareForRemoval(node: $0) }
        + nodes.map { .stopRemoved(node: $0) }
    case .surprise:
      script = nodes.map { .stopRemoved(node: $0) }
    }
    return HardwareRemovalPlan(root: root, ordering: ordering, script: script)
  }

  private static func plans(input: [UInt8], recordBase: Int) -> [HardwareRemovalPlan] {
    let shape = Coding.byte(input, at: recordBase)
    let count: Int
    if shape & 0x20 != 0 {
      count = 0
    } else if shape & 0x40 != 0 {
      count = 2 + Int(shape & 1)
    } else {
      count = 1 + Int(shape % 3)
    }
    guard count != 0 else { return [] }
    let overlap = shape & 0x40 != 0
    let first = Self.plan(
      input: input, recordBase: recordBase, index: 0, forcedOverlapWith: nil)
    var output = [first]
    for index in 1..<count {
      output.append(
        Self.plan(
          input: input, recordBase: recordBase, index: index,
          forcedOverlapWith: overlap ? first.root : nil))
    }
    return output
  }

  private static func validBatch(_ removals: [HardwareRemovalPlan]) -> Bool {
    var roots = Set<UInt64>()
    var nodes = Set<UInt64>()
    for plan in removals {
      guard roots.insert(plan.root).inserted else { return false }
      var local = Set<UInt64>()
      for step in plan.script { local.insert(step.node) }
      guard nodes.isDisjoint(with: local) else { return false }
      nodes.formUnion(local)
    }
    return true
  }

  private static func generation(exact: UInt64?, mode: UInt8, salt: UInt64) -> UInt64 {
    let live = exact ?? 1
    switch mode % 8 {
    case 0: return live
    case 1: return live == 0 ? 0 : live - 1
    case 2: return live &+ 1
    case 3: return 0
    case 4: return UInt64.max
    case 5: return 1 + salt % 8
    case 6: return exact == nil ? 0 : live
    default: return salt
    }
  }

  private static func failureText(length: Int) -> String {
    guard length != 0 else { return "" }
    return String(repeating: "x", count: length)
  }

  private static func textLength(_ selector: UInt8, salt: UInt64) -> Int {
    switch selector % 8 {
    case 0: return 0
    case 1: return 1
    case 2: return 255
    case 3: return 256
    case 4: return 257
    case 5: return 300
    case 6: return Int(salt % 301)
    default: return 5
    }
  }

  private static func result(input: [UInt8], descriptor: Int, auxiliary: Int) -> Result<Void, DriverError> {
    let salt = Coding.uint64(input, at: auxiliary)
    let text = failureText(
      length: textLength(Coding.byte(input, at: descriptor + 5), salt: salt))
    switch Coding.byte(input, at: descriptor + 4) % 9 {
    case 0: return .success(())
    case 1: return .failure(.deviceNotResponding)
    case 2: return .failure(.deviceRemoved)
    case 3: return .failure(.outOfMemory)
    case 4: return .failure(.firmwareMissing(text))
    case 5: return .failure(.firmwareRejected(text))
    case 6: return .failure(.unsupported(text))
    case 7: return .failure(.invalidRequest(text))
    default:
      return .failure(.hardware(UInt32(truncatingIfNeeded: salt), text))
    }
  }

  // MARK: Independent removal-machine transcriptions

  private struct OracleExecution: Sendable {
    let root: UInt64
    let ordering: RemovalOrdering
    var steps: [RemovalStep]
    var nextIndex = 0
    var nextGeneration: UInt64 = 0
    var current: RemovalDriverCall?
    var completedCount = 0
    var failures: [HardwareRemovalFailure] = []

    init(plan: HardwareRemovalPlan) {
      root = plan.root
      ordering = plan.ordering
      steps = plan.script
    }

    var finished: Bool { current == nil && nextIndex == steps.count }

    private static func bounded(_ text: String) -> String {
      text.count > 256 ? String(text.prefix(256)) : text
    }

    private static func bounded(_ error: DriverError) -> DriverError {
      switch error {
      case .deviceNotResponding, .deviceRemoved, .outOfMemory: return error
      case .firmwareMissing(let text): return .firmwareMissing(bounded(text))
      case .firmwareRejected(let text): return .firmwareRejected(bounded(text))
      case .unsupported(let text): return .unsupported(bounded(text))
      case .invalidRequest(let text): return .invalidRequest(bounded(text))
      case .hardware(let code, let text): return .hardware(code, bounded(text))
      }
    }

    private mutating func issue() -> RemovalDriverCall? {
      guard current == nil, nextIndex < steps.count else { return nil }
      nextGeneration &+= 1
      if nextGeneration == 0 { nextGeneration = 1 }
      let call = RemovalDriverCall(generation: nextGeneration, step: steps[nextIndex])
      nextIndex += 1
      current = call
      return call
    }

    mutating func start() -> RemovalDriverCall? {
      current ?? issue()
    }

    mutating func retryCurrent() -> RemovalDriverCall? {
      guard let outstanding = current else { return nil }
      nextGeneration &+= 1
      if nextGeneration == 0 { nextGeneration = 1 }
      let retry = RemovalDriverCall(generation: nextGeneration, step: outstanding.step)
      current = retry
      return retry
    }

    mutating func complete(
      _ call: RemovalDriverCall, result: Result<Void, DriverError>
    ) -> RemovalAdvance {
      guard let outstanding = current else { return .rejected(.unknownCall) }
      guard call == outstanding else {
        if call.step == outstanding.step, call.generation < outstanding.generation {
          return .rejected(.staleCall)
        }
        return .rejected(.unknownCall)
      }
      if case .failure(let error) = result {
        failures.append(HardwareRemovalFailure(step: call.step, error: Self.bounded(error)))
      }
      completedCount += 1
      current = nil
      guard let next = issue() else { return .finished }
      return .issued(next)
    }
  }

  private struct OracleBatch: Sendable {
    var executions: [OracleExecution]
    var started = false
    var unfinishedCount: Int
    var nextGeneration: UInt64 = 0
    var indexOfGeneration: [UInt64: Int] = [:]
    var outstandingByIndex: [Int: HardwareRemovalBatchCall] = [:]
    var indexOfRoot: [UInt64: Int] = [:]
    var completedCount = 0
    var failures: [HardwareRemovalBatchFailure] = []

    init(removals: [HardwareRemovalPlan]) {
      executions = removals.map(OracleExecution.init(plan:))
      unfinishedCount = executions.reduce(0) { $0 + ($1.finished ? 0 : 1) }
    }

    var finished: Bool { unfinishedCount == 0 }

    var outstandingCalls: [HardwareRemovalBatchCall] {
      executions.indices.compactMap { outstandingByIndex[$0] }
    }

    private mutating func mint(
      for index: Int, step: RemovalStep
    ) -> HardwareRemovalBatchCall {
      nextGeneration &+= 1
      if nextGeneration == 0 { nextGeneration = 1 }
      let call = HardwareRemovalBatchCall(
        generation: nextGeneration, root: executions[index].root, step: step)
      indexOfGeneration[nextGeneration] = index
      outstandingByIndex[index] = call
      indexOfRoot[call.root] = index
      return call
    }

    @discardableResult
    mutating func start() -> [HardwareRemovalBatchCall] {
      if !started {
        started = true
        for index in executions.indices where !executions[index].finished {
          if let inner = executions[index].start() {
            _ = mint(for: index, step: inner.step)
          }
        }
      }
      return outstandingCalls
    }

    mutating func retry(_ call: HardwareRemovalBatchCall) -> HardwareRemovalBatchCall? {
      guard let index = indexOfGeneration[call.generation],
        outstandingByIndex[index] == call,
        executions[index].retryCurrent() != nil
      else { return nil }
      indexOfGeneration[call.generation] = nil
      return mint(for: index, step: call.step)
    }

    mutating func complete(
      _ call: HardwareRemovalBatchCall, result: Result<Void, DriverError>
    ) -> HardwareRemovalBatchAdvance {
      guard let index = indexOfGeneration[call.generation],
        let outstanding = outstandingByIndex[index], outstanding == call
      else {
        if let index = indexOfRoot[call.root], let live = outstandingByIndex[index],
          live.step == call.step, call.generation < live.generation
        {
          return .rejected(.staleCall)
        }
        return .rejected(.unknownCall)
      }
      guard let inner = executions[index].current else { return .rejected(.unknownCall) }
      let advance = executions[index].complete(inner, result: result)
      if case .rejected = advance { return .rejected(.unknownCall) }

      indexOfGeneration[call.generation] = nil
      outstandingByIndex[index] = nil
      completedCount += 1
      if case .failure = result, let failure = executions[index].failures.last {
        failures.append(
          HardwareRemovalBatchFailure(
            root: executions[index].root, step: failure.step, error: failure.error))
      }

      switch advance {
      case .issued(let next):
        return .issued(mint(for: index, step: next.step))
      case .finished:
        unfinishedCount -= 1
        if unfinishedCount == 0 { return .finished }
        return .subtreeFinished(root: executions[index].root)
      case .rejected:
        return .rejected(.unknownCall)
      }
    }
  }

  // MARK: Evidence mutation and comparison

  private static func singleCall(
    exact: RemovalDriverCall?, mode: UInt8, salt: UInt64
  ) -> RemovalDriverCall {
    let token = generation(exact: exact?.generation, mode: mode, salt: salt)
    if let exact, mode % 8 != 7 { return RemovalDriverCall(generation: token, step: exact.step) }
    let node = UInt64(truncatingIfNeeded: salt)
    return RemovalDriverCall(generation: token, step: .stopRemoved(node: node))
  }

  private static func batchCall(
    exact: HardwareRemovalBatchCall?, mode: UInt8, salt: UInt64
  ) -> HardwareRemovalBatchCall {
    let token = generation(exact: exact?.generation, mode: mode, salt: salt)
    if let exact, mode % 8 != 7 {
      return HardwareRemovalBatchCall(generation: token, root: exact.root, step: exact.step)
    }
    let node = UInt64(truncatingIfNeeded: salt)
    return HardwareRemovalBatchCall(
      generation: token, root: salt &+ 1, step: .stopRemoved(node: node))
  }

  private static func sameExecution(
    actual: HardwareRemovalExecution, oracle: OracleExecution
  ) -> Bool {
    actual.root == oracle.root && actual.ordering == oracle.ordering
      && actual.finished == oracle.finished && actual.current == oracle.current
      && actual.completedCount == oracle.completedCount && actual.failures == oracle.failures
  }

  private static func compareState(
    actualSingle: HardwareRemovalExecution?, oracleSingle: OracleExecution?,
    actualBatch: HardwareRemovalBatchExecution?, oracleBatch: OracleBatch?
  ) -> DeviceKitFuzzOutcome? {
    guard (actualSingle == nil) == (oracleSingle == nil) else {
      return Coding.violation(Invariant.admissionMismatch)
    }
    if let actualSingle, let oracleSingle, !sameExecution(actual: actualSingle, oracle: oracleSingle) {
      return Coding.violation(Invariant.singleStateMismatch)
    }
    guard (actualBatch == nil) == (oracleBatch == nil) else {
      return Coding.violation(Invariant.admissionMismatch)
    }
    if let actualBatch, let oracleBatch {
      guard actualBatch.finished == oracleBatch.finished,
        actualBatch.outstandingCalls == oracleBatch.outstandingCalls,
        actualBatch.completedCount == oracleBatch.completedCount,
        actualBatch.failures == oracleBatch.failures,
        actualBatch.executions.count == oracleBatch.executions.count
      else { return Coding.violation(Invariant.batchStateMismatch) }
      for index in actualBatch.executions.indices {
        guard sameExecution(
          actual: actualBatch.executions[index], oracle: oracleBatch.executions[index])
        else { return Coding.violation(Invariant.batchStateMismatch) }
      }
    }
    return nil
  }

  // MARK: Event execution

  private static func executeEvent(
    input: [UInt8], descriptor: Int, auxiliary: Int,
    actualSingle: inout HardwareRemovalExecution?, oracleSingle: inout OracleExecution?,
    actualBatch: inout HardwareRemovalBatchExecution?, oracleBatch: inout OracleBatch?,
    coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let kind = Coding.byte(input, at: descriptor)
    let generationMode = Coding.byte(input, at: descriptor + 3)
    let salt = Coding.uint64(input, at: auxiliary)
    let operation = kind % 8
    let generationRelevant = operation != 0 && operation != 5
    if generationRelevant, generationMode % 8 != 0 || operation == 6 || operation == 7 {
      coverage.insert(Coverage.foreignEvidence)
    }

    switch operation {
    case 0:
      coverage.insert(Coverage.startEffect)
      let actualStart = actualSingle?.start()
      let oracleStart = oracleSingle?.start()
      guard actualStart == oracleStart else {
        return Coding.violation(Invariant.singleEffectMismatch)
      }
      let actualBatchStart = actualBatch?.start()
      let oracleBatchStart = oracleBatch?.start()
      guard actualBatchStart == oracleBatchStart else {
        return Coding.violation(Invariant.batchEffectMismatch)
      }
    case 1, 7:
      coverage.insert(Coverage.retryEffect)
      let mode = kind % 8 == 7 ? 4 : generationMode
      // A serialized retry is an operation on the current call itself, so
      // hostile retry identity is meaningful only in the batch API whose
      // calls cross independent subtrees.
      let actualRetry = actualSingle?.retryCurrent()
      let oracleRetry = oracleSingle?.retryCurrent()
      guard actualRetry == oracleRetry else {
        return Coding.violation(Invariant.singleEffectMismatch)
      }
      let batchExact = selectedBatchCall(oracleBatch: oracleBatch, selector: Coding.byte(input, at: descriptor + 1))
      let batchToken = batchCall(exact: batchExact, mode: mode, salt: salt)
      let actualBatchRetry = actualBatch?.retry(batchToken)
      let oracleBatchRetry = oracleBatch?.retry(batchToken)
      guard actualBatchRetry == oracleBatchRetry else {
        return Coding.violation(Invariant.batchEffectMismatch)
      }
    case 2, 6:
      coverage.insert(Coverage.completionEffect)
      let answer = result(input: input, descriptor: descriptor, auxiliary: auxiliary)
      if case .failure = answer { coverage.insert(Coverage.driverFailure) }
      let mode = kind % 8 == 6 ? 4 : generationMode
      let token = singleCall(exact: oracleSingle?.current, mode: mode, salt: salt)
      let actualAdvance = actualSingle?.complete(token, result: answer)
      let oracleAdvance = oracleSingle?.complete(token, result: answer)
      guard actualAdvance == oracleAdvance else {
        return Coding.violation(Invariant.singleEffectMismatch)
      }
    case 3:
      coverage.insert(Coverage.retryEffect)
      let exact = selectedBatchCall(oracleBatch: oracleBatch, selector: Coding.byte(input, at: descriptor + 1))
      let token = batchCall(exact: exact, mode: generationMode, salt: salt)
      let actualRetry = actualBatch?.retry(token)
      let oracleRetry = oracleBatch?.retry(token)
      guard actualRetry == oracleRetry else {
        return Coding.violation(Invariant.batchEffectMismatch)
      }
    case 4:
      coverage.insert(Coverage.completionEffect)
      let answer = result(input: input, descriptor: descriptor, auxiliary: auxiliary)
      if case .failure = answer { coverage.insert(Coverage.driverFailure) }
      let exact = selectedBatchCall(oracleBatch: oracleBatch, selector: Coding.byte(input, at: descriptor + 1))
      let token = batchCall(exact: exact, mode: generationMode, salt: salt)
      let actualAdvance = actualBatch?.complete(token, result: answer)
      let oracleAdvance = oracleBatch?.complete(token, result: answer)
      guard actualAdvance == oracleAdvance else {
        return Coding.violation(Invariant.batchEffectMismatch)
      }
    default:
      // Batch start is explicitly idempotent: repeating it is an inventory
      // and must never duplicate one outstanding driver operation.
      coverage.insert(Coverage.startEffect)
      let actualStart = actualBatch?.start()
      let oracleStart = oracleBatch?.start()
      guard actualStart == oracleStart else {
        return Coding.violation(Invariant.batchEffectMismatch)
      }
    }

    if actualSingle?.finished == true { coverage.insert(Coverage.singleFinished) }
    if actualBatch?.finished == true { coverage.insert(Coverage.batchFinished) }
    return compareState(
      actualSingle: actualSingle, oracleSingle: oracleSingle,
      actualBatch: actualBatch, oracleBatch: oracleBatch)
  }

  private static func selectedBatchCall(
    oracleBatch: OracleBatch?, selector: UInt8
  ) -> HardwareRemovalBatchCall? {
    guard let oracleBatch, !oracleBatch.outstandingCalls.isEmpty else { return nil }
    return oracleBatch.outstandingCalls[Int(selector) % oracleBatch.outstandingCalls.count]
  }

  /// Execute one input. Every record, decoded plan and scripted event
  /// consumes cooperative budget before use; incomplete execution is reported
  /// rather than passing partial work.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let removals = Self.plans(input: input, recordBase: base)
      for _ in removals { guard budget.consume() else { return .incomplete } }
      if removals.isEmpty { coverage.insert(Coverage.emptyBatch) }

      var actualSingle: HardwareRemovalExecution? = removals.first.map {
        HardwareRemovalExecution(plan: $0)
      }
      var oracleSingle: OracleExecution? = removals.first.map(OracleExecution.init(plan:))
      if actualSingle != nil { coverage.insert(Coverage.singleMachine) }

      let admission = Self.validBatch(removals)
      var actualBatch = HardwareRemovalBatchExecution(removals: removals)
      var oracleBatch: OracleBatch? = admission ? OracleBatch(removals: removals) : nil
      if !admission { coverage.insert(Coverage.invalidBatch) }
      guard (actualBatch == nil) == (oracleBatch == nil) else {
        return Coding.violation(Invariant.admissionMismatch)
      }
      if let outcome = Self.compareState(
        actualSingle: actualSingle, oracleSingle: oracleSingle,
        actualBatch: actualBatch, oracleBatch: oracleBatch)
      {
        return outcome
      }

      for event in 0..<Self.maximumEvents {
        guard budget.consume() else { return .incomplete }
        let descriptor = base + Self.eventBase + event * Self.eventStride
        if let outcome = Self.executeEvent(
          input: input, descriptor: descriptor,
          auxiliary: Self.auxiliaryOffset(recordBase: base, event: event),
          actualSingle: &actualSingle, oracleSingle: &oracleSingle,
          actualBatch: &actualBatch, oracleBatch: &oracleBatch,
          coverage: &coverage)
        {
          return outcome
        }
      }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one hardware-removal campaign closure.
public func executeDeviceKitRemovalFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitRemovalFuzzTarget().execute(input: input, budget: &budget)
}
