// The boot-policy coverage shape of train 26.11.1's extended-startup-check
// option. Validation proves that the option may reach the kernel; this type
// turns that authenticated bit into the exact self-check domains and slow
// passes a composition must run. It deliberately does not schedule kernel
// subsystems: the composition owns execution order, while this package owns
// the meaning of the handoff option it validated.

/// One kernel startup self-check domain named by train 26.11.1.
///
/// The domains are evidence boundaries, not a boot order. A composition may
/// initialize memory before the heap or before scheduler and object state as
/// its own architecture requires, but it may not silently omit a required
/// pass or treat an extended slow pass as a substitute for it.
public enum KernelStartupSelfCheckDomain: UInt8, Equatable, Sendable {
  /// The composition heap check: fixed backing, ownership, boundary and free
  /// state before later startup allocations depend on it.
  case compositionHeap = 0
  /// Memory-management startup checks over the admitted handoff, physical
  /// inventory, translation state and allocator evidence.
  case memory = 1
  /// Scheduler startup checks over run-queue, thread and processor evidence.
  case scheduler = 2
  /// Object-system startup checks over object spaces, handles, rights and
  /// lifecycle evidence.
  case objects = 3
}

/// One pass within a startup self-check domain.
public enum KernelStartupSelfCheckPass: UInt8, Equatable, Sendable {
  /// The always-required production pass. This pass is part of every valid
  /// boot and is never conditional on command options.
  case required = 0
  /// The extended slow pass. This pass exists only when the authenticated
  /// extended-startup-check option reaches the kernel; it adds coverage the
  /// production boot may skip because the required pass already succeeded.
  case extendedSlow = 1
}

/// One startup self-check obligation.
public struct KernelStartupSelfCheckStep: Equatable, Sendable {
  /// The subsystem evidence checked.
  public let domain: KernelStartupSelfCheckDomain
  /// The pass owed for that subsystem.
  public let pass: KernelStartupSelfCheckPass

  /// Compose one obligation. The initializer is public because kernel
  /// compositions may need to compare or reconstruct checklist evidence while
  /// bringing up a stage, but constructing a step grants no authority to omit
  /// the canonical plan's other steps.
  public init(domain: KernelStartupSelfCheckDomain, pass: KernelStartupSelfCheckPass) {
    self.domain = domain
    self.pass = pass
  }
}

/// The exact allocation-free self-check coverage owed by one admitted boot
/// policy.
///
/// Exactly `count` leading entries of the fixed canonical inventory are
/// meaningful. The inventory orders required passes before extended slow
/// passes so admission tests, tracing and composition wiring all name the
/// same evidence. It is coverage evidence rather than permission to execute
/// in this order: kernel memory, scheduler and object initialization already
/// have their own causal order outside this package.
public struct KernelStartupSelfCheckPlan: Equatable, Sendable {
  /// Whether the authenticated handoff requested extended startup checks.
  public let extended: Bool
  /// Number of valid canonical checklist entries.
  public let count: Int
  /// Fixed checklist storage, internal so padding can never become public
  /// evidence. Entries after `count` repeat the first required step.
  let steps: InlineArray<8, KernelStartupSelfCheckStep>

  /// Construct the canonical coverage for one already admitted boot policy.
  /// Every domain owes its required pass on every boot. When the authenticated
  /// option is set, every domain also owes its extended slow pass; the option
  /// is all-or-nothing across the domains because the train assigns one bit,
  /// not four independent tuning knobs.
  public init(policy: KernelBootPolicy) {
    self.extended = policy.extendedStartupChecks
    self.count = policy.extendedStartupChecks ? 8 : 4
    let padding = KernelStartupSelfCheckStep(domain: .compositionHeap, pass: .required)
    var values = InlineArray<8, KernelStartupSelfCheckStep>(repeating: padding)
    values[0] = KernelStartupSelfCheckStep(domain: .compositionHeap, pass: .required)
    values[1] = KernelStartupSelfCheckStep(domain: .memory, pass: .required)
    values[2] = KernelStartupSelfCheckStep(domain: .scheduler, pass: .required)
    values[3] = KernelStartupSelfCheckStep(domain: .objects, pass: .required)
    values[4] = KernelStartupSelfCheckStep(domain: .compositionHeap, pass: .extendedSlow)
    values[5] = KernelStartupSelfCheckStep(domain: .memory, pass: .extendedSlow)
    values[6] = KernelStartupSelfCheckStep(domain: .scheduler, pass: .extendedSlow)
    values[7] = KernelStartupSelfCheckStep(domain: .objects, pass: .extendedSlow)
    self.steps = values
  }

  /// Compare complete checklist evidence, including fixed storage. Padding is
  /// deterministic, so fixed-array equality remains exact even though only the
  /// first `count` entries are meaningful obligations.
  public static func == (left: Self, right: Self) -> Bool {
    guard left.extended == right.extended, left.count == right.count else { return false }
    for index in 0..<8 where left.steps[index] != right.steps[index] { return false }
    return true
  }

  /// One canonical checklist entry, or nil outside `count`. The checked form
  /// prevents padding from becoming evidence.
  public func step(at index: Int) -> KernelStartupSelfCheckStep? {
    index >= 0 && index < count ? steps[index] : nil
  }

  /// Whether one already composed obligation is part of this plan. This
  /// whole-step form keeps consumers from accidentally pairing a domain from
  /// one checklist entry with the pass of another.
  public func includes(_ step: KernelStartupSelfCheckStep) -> Bool {
    includes(domain: step.domain, pass: step.pass)
  }

  /// Whether the exact obligation is part of this plan.
  public func includes(
    domain: KernelStartupSelfCheckDomain, pass: KernelStartupSelfCheckPass
  ) -> Bool {
    for index in 0..<count where steps[index].domain == domain && steps[index].pass == pass {
      return true
    }
    return false
  }

  /// Whether `domain` owes its extended slow pass under this policy. The
  /// required pass is represented separately and is always owed.
  public func extendedSlowPassIncluded(in domain: KernelStartupSelfCheckDomain) -> Bool {
    includes(domain: domain, pass: .extendedSlow)
  }
}
