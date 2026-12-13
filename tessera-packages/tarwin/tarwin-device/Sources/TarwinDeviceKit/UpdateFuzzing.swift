// Driver-update ownership fuzz oracle (DeviceKit.md sections 8.8 and 20.4).
// Deterministic records boundary-encode node lifetimes, installation offers,
// outstanding-request transitions, continuous idle time, exact or foreign
// timer/completion generations and removal. Every decision is compared with
// an independent transcription of the update center.

/// The deterministic driver-update oracle. Installation transport, process
/// replacement, monotonic timer delivery and the ordinary restart path are
/// composition evidence; this target owns live-node admission, continuous
/// idle evidence, generation identity, update collapsing and removal
/// inertness.
public struct DeviceKitDriverUpdateFuzzTarget: Sendable {
  /// One deterministic scenario. Bytes 0...15 select the initial node
  /// population, time base and offer shape. Six ten-byte event descriptors
  /// occupy bytes 16...75; bytes 76...95 are further integer evidence for
  /// those events. Missing bytes decode as zero.
  private static let recordBytes = 96
  private static let maximumEvents = 6
  private static let eventBase = 16
  private static let eventStride = 10
  private static let probeNodes: [UInt64] = [0, 1, 2, 3, 4, UInt64.max]

  public init() {}

  private enum Invariant {
    static let decisionMismatch: UInt64 = 1
    static let supervisionMismatch: UInt64 = 2
    static let timerMismatch: UInt64 = 3
    static let replacementMismatch: UInt64 = 4
    static let waitingMismatch: UInt64 = 5
  }

  private enum Coverage {
    static let emptyDecision: UInt64 = 0x1_0000
    static let timerDecision: UInt64 = 0x2_0000
    static let startDecision: UInt64 = 0x4_0000
    static let zeroRestartState: UInt64 = 0x8_0000
    static let removal: UInt64 = 0x10_0000
    static let foreignGeneration: UInt64 = 0x20_0000
    static let unknownNode: UInt64 = 0x40_0000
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

    /// Boundary-select integer evidence. Exact continuous-idle edges,
    /// wrapping values and ordinary small values are adjacent mutations.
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

  // MARK: Input decoding

  private static func node(_ selector: UInt8) -> UInt64 {
    switch selector % 8 {
    case 0: return 1
    case 1: return 2
    case 2: return 3
    case 3: return 0
    case 4: return 4
    case 5: return UInt64.max
    case 6: return 1
    default: return 2
    }
  }

  private static func timeDelta(_ selector: UInt8, salt: UInt64) -> UInt64 {
    switch selector % 14 {
    case 0: return 0
    case 1: return 1
    case 2: return 99
    case 3: return 100
    case 4: return 101
    case 5: return 999
    case 6: return 1_000
    case 7: return UInt64.max
    case 8: return UInt64.max - 98
    case 9: return 0xffff_ffff
    default: return salt % 128
    }
  }

  private static func count(_ selector: UInt8, salt: UInt64) -> UInt64 {
    switch selector % 8 {
    case 0: return 0
    case 1: return 1
    case 2: return 2
    case 3: return UInt64.max
    case 4: return 0xffff
    default: return salt % 4
    }
  }

  private static func versionString(_ selector: UInt8) -> String {
    switch selector % 6 {
    case 0: return "v0"
    case 1: return "v1"
    case 2: return "v2"
    case 3: return "v3"
    case 4: return ""
    default: return "v-ordinary"
    }
  }

  private static func driverAPI(_ selector: UInt8) -> DriverAPIVersion {
    let version: DriverAPIVersion?
    switch selector % 4 {
    case 0:
      version = DriverAPIVersion(year: 26, month: 11)
    case 1:
      version = DriverAPIVersion(year: 26, month: 12)
    case 2:
      version = DriverAPIVersion(year: 27, month: 1)
    default:
      version = DriverAPIVersion(year: 27, month: 6)
    }
    // Every branch above is inside the section 19 version shape. Keeping the
    // conversion explicit means a future edit cannot silently manufacture a
    // malformed typed version as fuzz evidence.
    guard let version else { return DriverAPIVersion(year: 26, month: 11)! }
    return version
  }

  private static func auxiliaryOffset(recordBase: Int, event: Int) -> Int {
    recordBase + 76 + event * 2
  }

  private static func offer(input: [UInt8], at descriptor: Int, auxiliary: Int) -> DriverUpdateOffer {
    let packageSelector = Coding.byte(input, at: descriptor + 7)
    let driverSelector = Coding.byte(input, at: descriptor + 8)
    let package: String
    switch packageSelector % 5 {
    case 0: package = "package-a"
    case 1: package = "package-b"
    case 2: package = ""
    case 3: package = "shared-package"
    default: package = "package-ordinary"
    }
    let driver: String
    switch driverSelector % 5 {
    case 0: driver = "driver-a"
    case 1: driver = "driver-b"
    case 2: driver = ""
    case 3: driver = "shared-driver"
    default: driver = "driver-ordinary"
    }
    let digest = Coding.edge64(Coding.uint64(input, at: auxiliary), maximum: 1024)
    return DriverUpdateOffer(
      package: package, driver: driver,
      version: versionString(Coding.byte(input, at: descriptor + 5)),
      packageDigest: digest,
      driverAPI: driverAPI(Coding.byte(input, at: descriptor + 9)))
  }

  private static func generation(
    exact: UInt64?, mode: UInt8, salt: UInt64
  ) -> UInt64 {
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

  // MARK: Independent update-center transcription

  private struct OracleRow: Sendable {
    var pending: DriverUpdateOffer?
    var pendingZeroRestartState = false
    var idleSince: UInt64?
    var replacing = false
    var timer: (generation: UInt64, dueAt: UInt64)?
    var replacementInFlight: UInt64?
  }

  private struct OracleCenter: Sendable {
    var rows: [UInt64: OracleRow] = [:]
    var nextGeneration: UInt64 = 0

    var supervisedNodeCount: Int { rows.count }

    mutating func mintGeneration() -> UInt64 {
      nextGeneration &+= 1
      if nextGeneration == 0 { nextGeneration = 1 }
      return nextGeneration
    }

    mutating func nodeDiscovered(_ node: UInt64) {
      guard rows[node] == nil else { return }
      rows[node] = OracleRow()
    }

    func waitingForIdle(node: UInt64) -> Bool {
      guard let row = rows[node] else { return false }
      return row.pending != nil && !row.replacing
    }

    func pendingTimer(for node: UInt64) -> (generation: UInt64, dueAt: UInt64)? {
      rows[node]?.timer
    }

    func replacementInFlight(for node: UInt64) -> UInt64? {
      rows[node]?.replacementInFlight
    }

    private static func idleDeadline(_ row: OracleRow) -> UInt64? {
      guard row.pending != nil, !row.replacing, let since = row.idleSince else { return nil }
      return since &+ DriverUpdateCoordinator.idleMilliseconds
    }

    private static func evaluate(
      row: inout OracleRow, at now: UInt64
    ) -> DriverUpdateInstruction? {
      guard !row.replacing, let offer = row.pending, let since = row.idleSince,
        now &- since >= DriverUpdateCoordinator.idleMilliseconds
      else { return nil }
      row.pending = nil
      row.idleSince = nil
      row.replacing = true
      return DriverUpdateInstruction(
        offer: offer, zeroRestartState: row.pendingZeroRestartState)
    }

    private mutating func publish(
      node: UInt64, row: inout OracleRow, instruction: DriverUpdateInstruction?,
      into decision: inout DeviceKitDriverUpdateDecision
    ) {
      if let instruction {
        row.timer = nil
        let generation = mintGeneration()
        row.replacementInFlight = generation
        decision.starts.append(
          DeviceKitDriverUpdateStart(node: node, generation: generation, instruction: instruction))
        return
      }
      guard let deadline = Self.idleDeadline(row) else {
        row.timer = nil
        return
      }
      if row.timer?.dueAt == deadline { return }
      let generation = mintGeneration()
      row.timer = (generation: generation, dueAt: deadline)
      decision.timers.append(
        DeviceKitDriverUpdateTimer(node: node, generation: generation, dueAt: deadline))
    }

    mutating func install(
      node: UInt64, offer: DriverUpdateOffer, currentVersion: String,
      outstandingRequests: UInt64, at now: UInt64
    ) -> DeviceKitDriverUpdateDecision {
      guard var row = rows[node] else { return .empty }
      row.pending = offer
      row.pendingZeroRestartState = offer.version != currentVersion
      if !row.replacing {
        if outstandingRequests == 0 {
          if row.idleSince == nil { row.idleSince = now }
        } else {
          row.idleSince = nil
        }
      }
      var decision = DeviceKitDriverUpdateDecision()
      let instruction = Self.evaluate(row: &row, at: now)
      publish(node: node, row: &row, instruction: instruction, into: &decision)
      rows[node] = row
      return decision
    }

    mutating func outstandingRequests(
      node: UInt64, count: UInt64, at now: UInt64
    ) -> DeviceKitDriverUpdateDecision {
      guard var row = rows[node] else { return .empty }
      if !row.replacing {
        if count == 0 {
          if row.idleSince == nil { row.idleSince = now }
        } else {
          row.idleSince = nil
        }
      }
      var decision = DeviceKitDriverUpdateDecision()
      let instruction = Self.evaluate(row: &row, at: now)
      publish(node: node, row: &row, instruction: instruction, into: &decision)
      rows[node] = row
      return decision
    }

    mutating func idleTimerFired(
      node: UInt64, generation: UInt64, at now: UInt64
    ) -> DeviceKitDriverUpdateDecision {
      guard var row = rows[node], row.timer?.generation == generation else { return .empty }
      row.timer = nil
      let instruction = Self.evaluate(row: &row, at: now)
      var decision = DeviceKitDriverUpdateDecision()
      publish(node: node, row: &row, instruction: instruction, into: &decision)
      rows[node] = row
      return decision
    }

    mutating func replacementFinished(
      node: UInt64, generation: UInt64, outstandingRequests: UInt64, at now: UInt64
    ) -> DeviceKitDriverUpdateDecision {
      guard var row = rows[node], row.replacementInFlight == generation else { return .empty }
      row.replacementInFlight = nil
      row.replacing = false
      row.idleSince = row.pending != nil && outstandingRequests == 0 ? now : nil
      let instruction = Self.evaluate(row: &row, at: now)
      var decision = DeviceKitDriverUpdateDecision()
      publish(node: node, row: &row, instruction: instruction, into: &decision)
      rows[node] = row
      return decision
    }

    mutating func nodeRemovalBegan(_ node: UInt64) {
      rows[node] = nil
    }

    mutating func nodeRemoved(_ node: UInt64) {
      rows[node] = nil
    }
  }

  // MARK: State comparison and coverage

  private static func sameTimer(
    _ left: (generation: UInt64, dueAt: UInt64)?,
    _ right: (generation: UInt64, dueAt: UInt64)?
  ) -> Bool {
    switch (left, right) {
    case (nil, nil): return true
    case (.some(let a), .some(let b)):
      return a.generation == b.generation && a.dueAt == b.dueAt
    default: return false
    }
  }

  private static func compareVisibleState(
    actual: DeviceKitDriverUpdateCenter, oracle: OracleCenter
  ) -> DeviceKitFuzzOutcome? {
    guard actual.supervisedNodeCount == oracle.supervisedNodeCount else {
      return Coding.violation(Invariant.supervisionMismatch)
    }
    for node in probeNodes {
      guard actual.waitingForIdle(node: node) == oracle.waitingForIdle(node: node) else {
        return Coding.violation(Invariant.waitingMismatch)
      }
      guard sameTimer(actual.pendingTimer(for: node), oracle.pendingTimer(for: node)) else {
        return Coding.violation(Invariant.timerMismatch)
      }
      guard actual.replacementInFlight(for: node) == oracle.replacementInFlight(for: node) else {
        return Coding.violation(Invariant.replacementMismatch)
      }
    }
    return nil
  }

  private static func recordCoverage(
    decision: DeviceKitDriverUpdateDecision, node: UInt64, known: Bool,
    generationMode: UInt8, coverage: inout Set<UInt64>
  ) {
    if decision.isEmpty { coverage.insert(Coverage.emptyDecision) }
    if !decision.timers.isEmpty { coverage.insert(Coverage.timerDecision) }
    if !known { coverage.insert(Coverage.unknownNode) }
    if generationMode % 8 != 0 { coverage.insert(Coverage.foreignGeneration) }
    for start in decision.starts {
      coverage.insert(Coverage.startDecision)
      if start.instruction.zeroRestartState { coverage.insert(Coverage.zeroRestartState) }
    }
  }

  // MARK: Event execution

  private static func executeEvent(
    input: [UInt8], descriptor: Int, auxiliary: Int, now: UInt64,
    actual: inout DeviceKitDriverUpdateCenter, oracle: inout OracleCenter,
    coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let kind = Coding.byte(input, at: descriptor)
    let selectedNode = node(Coding.byte(input, at: descriptor + 1))
    let generationMode = Coding.byte(input, at: descriptor + 3)
    let countValue = count(
      Coding.byte(input, at: descriptor + 4), salt: Coding.uint64(input, at: auxiliary))
    let actualDecision: DeviceKitDriverUpdateDecision
    let oracleDecision: DeviceKitDriverUpdateDecision

    switch kind % 8 {
    case 0:
      actual.nodeDiscovered(selectedNode)
      oracle.nodeDiscovered(selectedNode)
      actualDecision = .empty
      oracleDecision = .empty
    case 1:
      let update = offer(input: input, at: descriptor, auxiliary: auxiliary)
      let currentVersion = versionString(Coding.byte(input, at: descriptor + 6))
      actualDecision = actual.install(
        node: selectedNode, offer: update, currentVersion: currentVersion,
        outstandingRequests: countValue, at: now)
      oracleDecision = oracle.install(
        node: selectedNode, offer: update, currentVersion: currentVersion,
        outstandingRequests: countValue, at: now)
    case 2:
      actualDecision = actual.outstandingRequests(node: selectedNode, count: countValue, at: now)
      oracleDecision = oracle.outstandingRequests(node: selectedNode, count: countValue, at: now)
    case 3:
      let exact = oracle.pendingTimer(for: selectedNode)?.generation
      let token = generation(
        exact: exact, mode: generationMode, salt: Coding.uint64(input, at: descriptor + 2))
      actualDecision = actual.idleTimerFired(node: selectedNode, generation: token, at: now)
      oracleDecision = oracle.idleTimerFired(node: selectedNode, generation: token, at: now)
    case 4:
      let exact = oracle.replacementInFlight(for: selectedNode)
      let token = generation(
        exact: exact, mode: generationMode, salt: Coding.uint64(input, at: descriptor + 2))
      actualDecision = actual.replacementFinished(
        node: selectedNode, generation: token, outstandingRequests: countValue, at: now)
      oracleDecision = oracle.replacementFinished(
        node: selectedNode, generation: token, outstandingRequests: countValue, at: now)
    case 5:
      actual.nodeRemovalBegan(selectedNode)
      oracle.nodeRemovalBegan(selectedNode)
      actualDecision = .empty
      oracleDecision = .empty
      coverage.insert(Coverage.removal)
    case 6:
      actual.nodeRemoved(selectedNode)
      oracle.nodeRemoved(selectedNode)
      actualDecision = .empty
      oracleDecision = .empty
      coverage.insert(Coverage.removal)
    default:
      // A repeated discovery is bookkeeping noise and must remain inert.
      actual.nodeDiscovered(selectedNode)
      oracle.nodeDiscovered(selectedNode)
      actualDecision = .empty
      oracleDecision = .empty
    }

    guard actualDecision == oracleDecision else {
      return Coding.violation(Invariant.decisionMismatch)
    }
    recordCoverage(
      decision: actualDecision, node: selectedNode,
      known: oracle.rows[selectedNode] != nil, generationMode: generationMode,
      coverage: &coverage)
    return compareVisibleState(actual: actual, oracle: oracle)
  }

  /// Execute one input. Every record, initial node admission and scripted
  /// event consumes cooperative budget before use; incomplete execution is
  /// reported rather than passing partial work.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      var actual = DeviceKitDriverUpdateCenter()
      var oracle = OracleCenter()
      let discovery = Coding.byte(input, at: base)
      var initialNodes: [UInt64] = []
      if discovery & 0x80 == 0 { initialNodes.append(1) }
      if discovery & 1 != 0 { initialNodes.append(2) }
      if discovery & 2 != 0 { initialNodes.append(3) }
      if discovery & 4 != 0 { initialNodes.append(0) }
      if discovery & 8 != 0 { initialNodes.append(UInt64.max) }
      if discovery & 16 != 0 { initialNodes.append(1) }
      for node in initialNodes {
        guard budget.consume() else { return .incomplete }
        actual.nodeDiscovered(node)
        oracle.nodeDiscovered(node)
      }
      if let outcome = Self.compareVisibleState(actual: actual, oracle: oracle) {
        return outcome
      }

      var now = Coding.edge64(Coding.uint64(input, at: base + 2), maximum: 10_000)
      for event in 0..<Self.maximumEvents {
        guard budget.consume() else { return .incomplete }
        let descriptor = base + Self.eventBase + event * Self.eventStride
        let deltaSalt = Coding.uint64(
          input, at: Self.auxiliaryOffset(recordBase: base, event: event))
        now &+= Self.timeDelta(Coding.byte(input, at: descriptor + 2), salt: deltaSalt)
        if let outcome = Self.executeEvent(
          input: input, descriptor: descriptor,
          auxiliary: Self.auxiliaryOffset(recordBase: base, event: event), now: now,
          actual: &actual, oracle: &oracle, coverage: &coverage)
        {
          return outcome
        }
      }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one driver-update campaign closure.
public func executeDeviceKitDriverUpdateFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitDriverUpdateFuzzTarget().execute(input: input, budget: &budget)
}
