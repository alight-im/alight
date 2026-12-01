// Runtime power policy (DeviceKit.md section 16). Pure decision logic: the
// manager shell owns family sessions, driver calls and monotonic time.

/// A low-latency requirement held through a family session (section 16.2.2).
/// The value is the greatest resume latency the client tolerates, in
/// milliseconds. Zero means the client does not tolerate a device suspend at
/// all. The family session owns acquisition and release; this value is only
/// the manager's decision input.
public struct PowerAssertion: Equatable, Sendable {
  public let maximumResumeLatencyMilliseconds: UInt64
  public init(maximumResumeLatencyMilliseconds: UInt64) {
    self.maximumResumeLatencyMilliseconds = maximumResumeLatencyMilliseconds
  }
}

/// What the manager should ask of one idle device.
public enum RuntimePowerDecision: Equatable, Sendable {
  /// Keep the device On: it is not idle, its idle delay has not elapsed, or
  /// a client tolerates no resume latency.
  case keepOn
  /// Ask the driver to suspend to this state. The driver performs the
  /// bus-state mapping of section 16.1.
  case suspend(NodePowerState)
}

/// The runtime-idle decision for one node. `idleDelayMilliseconds` is the
/// family-defined delay of section 16.2.1 and is deliberately not hard-coded
/// here: each family supplies its own value through its policy.
public struct RuntimePowerPolicy: Equatable, Sendable {
  public let idleDelayMilliseconds: UInt64

  public init(idleDelayMilliseconds: UInt64) {
    self.idleDelayMilliseconds = idleDelayMilliseconds
  }

  /// The deepest state every current client tolerates. With no assertions
  /// there is no low-latency consumer and the device may go Off. A zero-ms
  /// assertion keeps it On; up to 1 ms permits Idle; up to 10 ms permits
  /// Standby; anything longer permits Off (DV-012). The strictest assertion
  /// wins.
  public func deepestToleratedState(assertions: [PowerAssertion]) -> NodePowerState {
    guard let strictest = assertions.map(\.maximumResumeLatencyMilliseconds).min() else {
      return .off
    }
    if strictest == 0 { return .on }
    if strictest <= 1 { return .idle }
    if strictest <= 10 { return .standby }
    return .off
  }

  /// Evaluate one node at monotonic millisecond time `now`. `idleSince` is
  /// nil while the family still reports activity (open sessions, outstanding
  /// requests or active streams); otherwise it is the first stamp at which
  /// the family observed the device continuously idle.
  public func evaluate(
    idleSince: UInt64?, now: UInt64, assertions: [PowerAssertion]
  ) -> RuntimePowerDecision {
    guard let idleSince else { return .keepOn }
    guard now &- idleSince >= idleDelayMilliseconds else { return .keepOn }
    let target = deepestToleratedState(assertions: assertions)
    return target == .on ? .keepOn : .suspend(target)
  }
}

/// One manager action in a system-sleep script. Wake-event selection itself
/// belongs to the power service (section 16.4); the manager receives that
/// selection and leaves the selected sources armed while their devices are
/// suspended.
public enum SystemSleepStep: Equatable, Sendable {
  case armWake(node: UInt64, events: [String])
  case suspend(node: UInt64)
  case resume(node: UInt64)
  case disarmWake(node: UInt64)
}

/// Separate suspend and resume scripts because the power service can arm a
/// different set on a later sleep without recomputing device topology.
public struct SystemSleepScript: Equatable, Sendable {
  public let suspend: [SystemSleepStep]
  public let resume: [SystemSleepStep]
}

public extension DeviceKitRegistry {
  /// All nodes in power-plane order: every dependent before every power
  /// dependency it uses. Insertion validation rejects dependency cycles, so
  /// depth-first reverse postorder is a topological order; sorted node and
  /// dependency identifiers make unrelated portions deterministic.
  func powerPlaneOrder() -> [UInt64] {
    enum Mark { case visiting, done }
    var marks: [UInt64: Mark] = [:]
    var postorder: [UInt64] = []
    func visit(_ id: UInt64) {
      guard marks[id] == nil else { return }
      marks[id] = .visiting
      for dependency in nodes[id]?.powerDependencies.sorted() ?? [] {
        if marks[dependency] == nil { visit(dependency) }
      }
      marks[id] = .done
      postorder.append(id)
    }
    for id in nodes.keys.sorted() where marks[id] == nil { visit(id) }
    return postorder.reversed()
  }

  /// Script system suspend and resume (section 16.3). Suspension is in
  /// power-plane order and resume is exactly its reverse. For each selected
  /// wake-capable node, arming immediately precedes suspension and disarming
  /// immediately follows resume, so the source is armed for the whole sleep
  /// and never remains armed in normal running state (DV-024). Unknown nodes
  /// in `wakeEvents` are ignored rather than producing steps for devices the
  /// registry does not have.
  func systemSleepScript(wakeEvents: [UInt64: [String]]) -> SystemSleepScript {
    let order = powerPlaneOrder()
    var suspend: [SystemSleepStep] = []
    var resume: [SystemSleepStep] = []
    suspend.reserveCapacity(order.count * 2)
    resume.reserveCapacity(order.count * 2)
    for node in order {
      if let events = wakeEvents[node], !events.isEmpty, nodes[node] != nil {
        suspend.append(.armWake(node: node, events: events))
      }
      suspend.append(.suspend(node: node))
    }
    for node in order.reversed() {
      resume.append(.resume(node: node))
      if let events = wakeEvents[node], !events.isEmpty, nodes[node] != nil {
        resume.append(.disarmWake(node: node))
      }
    }
    return SystemSleepScript(suspend: suspend, resume: resume)
  }
}
