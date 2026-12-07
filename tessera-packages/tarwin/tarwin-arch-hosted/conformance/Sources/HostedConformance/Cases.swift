import TarwinArchHostedMachine

// Hosted conformance execution: the case model (Tarwin.md section 34.1,
// TarwinHosted.md HS-017). A case is one acceptance-catalog key executed
// natively against the hosted machine, driving the kernel packages' own
// production code on virtual CPUs. Its outcome is development evidence,
// never native acceptance.

/// The three outcomes a hosted case can report. They mirror the acceptance
/// vocabulary deliberately loosely — `notVerified` covers every way a case
/// could not execute what it names — because a hosted run can never be
/// upgraded into acceptance evidence either way.
public enum HostedCaseStatus: String, Sendable, Equatable {
  case pass
  case fail
  case notVerified = "not-verified"
}

/// One case's outcome: the status, one machine-readable summary line and the
/// exact observation rows the case gathered. The rows are the evidence; the
/// summary is audit context.
public struct HostedCaseOutcome: Sendable {
  public let status: HostedCaseStatus
  public let summary: String
  /// Case-specific evidence rows, already in final `field<TAB>value` form.
  /// They are emitted between the binding rows and the terminator of the
  /// case's capture, in order.
  public let rows: [String]

  public init(status: HostedCaseStatus, summary: String, rows: [String] = []) {
    self.status = status
    self.summary = summary
    self.rows = rows
  }

  public static func notVerified(_ reason: String) -> HostedCaseOutcome {
    HostedCaseOutcome(status: .notVerified, summary: reason)
  }

  public static func failed(_ summary: String, rows: [String] = []) -> HostedCaseOutcome {
    HostedCaseOutcome(status: .fail, summary: summary, rows: rows)
  }

  public static func passed(_ summary: String, rows: [String] = []) -> HostedCaseOutcome {
    HostedCaseOutcome(status: .pass, summary: summary, rows: rows)
  }
}

/// What a case is handed: the freshly booted machine it owns exclusively,
/// and a way to run a body on one of its virtual CPUs. Execution inside
/// `onCPU` is what makes kernel locking, interrupt masking and frame state
/// behave as they do in the kernel rather than in a bare host test.
public struct HostedCaseContext: Sendable {
  public let machine: HostedMachine

  /// Runs `body` on the machine's CPU `index` and returns its result, or nil
  /// when the CPU could not be entered. Cases treat nil as not-verified:
  /// the machine refused, not the kernel.
  public func onCPU<R>(_ index: Int, _ body: () throws -> R) rethrows -> R? {
    try machine.run(cpu: index, body)
  }
}

/// One conformance case: its acceptance-catalog key, the section 34.1 suite
/// it belongs to and the body that executes it against a fresh machine.
public struct HostedCase: Sendable {
  public let key: String
  public let suite: String
  public let title: String
  /// How many virtual CPUs the machine is booted with; cases that place or
  /// migrate threads need more than one.
  public let cpuCount: Int
  /// Interrupt lines and message vectors the machine is booted with.
  public let lineCount: Int
  public let messageVectorCount: Int
  /// Where the machine's invariant counter comes from. Manual time is the
  /// default because most kernel behavior is deterministic evidence; a case
  /// whose behavior is a real suspend, wake or latency interaction names the
  /// host counter explicitly.
  public let counter: HostedCounterKind
  /// Bytes of reset-reserved memory the machine's reset domain is booted
  /// with. Zero, the default, is the runner's ordinary domainless boot; a
  /// case whose evidence crosses a warm reset (the panic record of section
  /// 28.4) names the region the record must fit in.
  public let reservedBytes: Int
  public let body: @Sendable (HostedCaseContext) -> HostedCaseOutcome

  public init(
    key: String, suite: String, title: String, cpuCount: Int = 1,
    lineCount: Int = 0, messageVectorCount: Int = 0,
    counter: HostedCounterKind = .manual(start: 1_000), reservedBytes: Int = 0,
    body: @escaping @Sendable (HostedCaseContext) -> HostedCaseOutcome
  ) {
    self.key = key
    self.suite = suite
    self.title = title
    self.cpuCount = cpuCount
    self.lineCount = lineCount
    self.messageVectorCount = messageVectorCount
    self.counter = counter
    self.reservedBytes = reservedBytes
    self.body = body
  }
}

/// The section 34.1 suites the hosted execution knows, in catalog order.
public enum HostedSuiteName {
  public static let objectsIPC = "objects-ipc"
  public static let systemCalls = "system-calls"
  public static let scheduling = "scheduling"
  public static let memory = "memory"
  public static let allocator = "allocator"
  public static let loader = "loader"
  public static let synchronization = "synchronization"
  public static let time = "time"
  public static let security = "security"
  public static let power = "power"
  public static let bootUpdate = "boot-update"
  public static let devices = "devices"
  public static let gpu = "gpu"
  public static let hypervisor = "hypervisor"
  public static let probes = "probes"
  public static let trace = "trace"
  public static let limits = "limits"
}
