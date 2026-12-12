import TarwinSyscallExact

/// Independent mutable-evidence oracle for fused public `Thread.spawn` after
/// EX-269 has validated and frozen its options/name input. Unlike private
/// Thread.create, this operation builds the user stack region itself, applies
/// job and realtime policy before minting, admits the thread and makes it
/// runnable in one registry operation. Machine allocation, registry contents
/// and concurrent lifecycle evidence enter only through the explicit values
/// below.

/// The address-space reservation built for a fused spawn. A successful
/// reservation names the lowest address of guard + stack + control-block
/// region in the caller's user range.
public enum ThreadSpawnRegionEvidence: Equatable, Sendable {
  case reserved(base: UInt64)
  case invalidArgument
  case outOfMemory
}

/// The start edge inside the same admission operation. The thread has just
/// been joined and therefore cannot already have started; the visible failure
/// is the calling process beginning exit between admission and start.
public enum ThreadSpawnStartEvidence: Equatable, Sendable {
  case started
  case processExiting
}

/// Architecture facts needed to reproduce the spawn region layout exactly.
/// They are evidence because the oracle does not invent hardware page size,
/// default stack size or user address extent.
public struct ThreadSpawnLayoutMachineFacts: Equatable, Sendable {
  public var pageBytes: UInt64
  public var defaultStackBytes: UInt64
  public var userRange: Range<UInt64>

  public init(pageBytes: UInt64, defaultStackBytes: UInt64, userRange: Range<UInt64>) {
    self.pageBytes = pageBytes
    self.defaultStackBytes = defaultStackBytes
    self.userRange = userRange
  }
}

public struct ThreadSpawnRegionLayoutFacts: Equatable, Sendable {
  public var guardBytes: UInt64
  public var stackBytes: UInt64
  public var controlBytes: UInt64

  public init(guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64) {
    self.guardBytes = guardBytes
    self.stackBytes = stackBytes
    self.controlBytes = controlBytes
  }
}

/// Independent arithmetic for the kernel-built region. A zero stack is the
/// machine default and a zero guard one user page; both round up to pages,
/// the guard is raised to the architecture-independent 64 KiB floor, and the
/// control block occupies one page. Arithmetic that cannot fit the caller's
/// user range is malformed input rather than a memory-allocation failure.
public func assessThreadSpawnRegionLayout(
  stackSize: UInt64, guardSize: UInt64, machine: ThreadSpawnLayoutMachineFacts
) -> ThreadSpawnRegionLayoutFacts? {
  let page = machine.pageBytes
  guard page != 0, page & (page - 1) == 0,
    machine.userRange.lowerBound < machine.userRange.upperBound
  else { return nil }
  func rounded(_ value: UInt64) -> UInt64? {
    guard value <= UInt64.max - (page - 1) else { return nil }
    return (value + page - 1) & ~(page - 1)
  }
  guard let stack = rounded(stackSize == 0 ? machine.defaultStackBytes : stackSize), stack != 0,
    let askedGuard = rounded(guardSize == 0 ? page : guardSize),
    let minimumGuard = rounded(64 * 1024)
  else { return nil }
  let guardBytes = max(askedGuard, minimumGuard)
  let room = machine.userRange.upperBound - machine.userRange.lowerBound
  guard guardBytes <= room, stack <= room - guardBytes,
    page <= room - guardBytes - stack
  else { return nil }
  return ThreadSpawnRegionLayoutFacts(
    guardBytes: guardBytes, stackBytes: stack, controlBytes: page)
}

/// Mutable evidence behind one already valid frozen Thread.spawn input.
public struct ThreadSpawnControlEvidence: Equatable, Sendable {
  /// The job ceiling at the pre-mint policy check. Nil is missing/stale job
  /// policy evidence, which the production boundary reports InvalidArgument.
  public var precheckJobMaximumQos: UInt8?
  public var realtimeEntitled: Bool
  public var threadSpaceBound: Bool
  public var mint: ThreadObjectMintControlEvidence
  public var region: ThreadSpawnRegionEvidence
  public var preparation: ThreadMachinePreparationEvidence
  /// The job ceiling when admission later runs under the process/tree locks.
  /// It may have tightened since precheck; nil leaves the requested class.
  public var admissionJobMaximumQos: UInt8?
  public var admission: ThreadAdmissionControlEvidence
  public var handleInstallation: ThreadHandleInstallationControlEvidence
  public var start: ThreadSpawnStartEvidence

  public init(
    precheckJobMaximumQos: UInt8?,
    realtimeEntitled: Bool,
    threadSpaceBound: Bool,
    mint: ThreadObjectMintControlEvidence,
    region: ThreadSpawnRegionEvidence,
    preparation: ThreadMachinePreparationEvidence,
    admissionJobMaximumQos: UInt8?,
    admission: ThreadAdmissionControlEvidence,
    handleInstallation: ThreadHandleInstallationControlEvidence,
    start: ThreadSpawnStartEvidence
  ) {
    self.precheckJobMaximumQos = precheckJobMaximumQos
    self.realtimeEntitled = realtimeEntitled
    self.threadSpaceBound = threadSpaceBound
    self.mint = mint
    self.region = region
    self.preparation = preparation
    self.admissionJobMaximumQos = admissionJobMaximumQos
    self.admission = admission
    self.handleInstallation = handleInstallation
    self.start = start
  }
}

public struct ThreadSpawnControlSuccess: Equatable, Sendable {
  /// Zero exactly for a detached spawn; otherwise the installed handle.
  public var handle: UInt64
  public var threadKoid: UInt64
  public var initialQos: UInt8
  public var stackBase: UInt64
  public var threadControlBlock: UInt64

  public init(
    handle: UInt64, threadKoid: UInt64, initialQos: UInt8,
    stackBase: UInt64, threadControlBlock: UInt64
  ) {
    self.handle = handle
    self.threadKoid = threadKoid
    self.initialQos = initialQos
    self.stackBase = stackBase
    self.threadControlBlock = threadControlBlock
  }
}

public enum ThreadSpawnControlOutcome: Equatable, Sendable {
  case spawned(ThreadSpawnControlSuccess)
  case refused(SyscallErrorCode)
}

public enum ThreadSpawnControlStep: Equatable, Sendable {
  case validateFrozenSpawnInput
  case evaluateThreadRegionLayout
  case inspectJobPolicyAndRealtimeEntitlement
  case inspectThreadSpace
  case mintThreadObject
  case publishDiagnosticName
  case reserveThreadRegion
  case constructThreadLaunch
  case prepareThreadMachineContext
  case unmintThreadObject
  case selectRequestedQos
  case admitThread
  case installThreadHandle
  case publishThreadStart
  case notifyScheduler
  case closeInstalledThreadHandle
  case cancelThreadJoin
  case discardThreadMachineContext
  case releaseThreadRegion
}

public struct ThreadSpawnControlPlan: Equatable, Sendable {
  public var outcome: ThreadSpawnControlOutcome
  public var steps: [ThreadSpawnControlStep]

  public init(outcome: ThreadSpawnControlOutcome, steps: [ThreadSpawnControlStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate fused Thread.spawn. Region-layout arithmetic precedes job and
/// realtime policy, and both precede every allocation. Policy can still
/// tighten before admission, so the admitted class is the requested class
/// lowered by the ceiling current at that second edge. Any object or region
/// made by a failed spawn is removed before return; in particular a start
/// loss closes an attached handle before cancelling the join and discarding
/// the machine context.
public func assessThreadSpawnControlWire(
  options: ThreadSpawnOptionsWireFacts,
  machine: ThreadSpawnLayoutMachineFacts,
  evidence: ThreadSpawnControlEvidence
) -> ThreadSpawnControlPlan {
  var steps: [ThreadSpawnControlStep] = [
    .validateFrozenSpawnInput, .evaluateThreadRegionLayout,
  ]
  func refuse(_ error: SyscallErrorCode) -> ThreadSpawnControlPlan {
    ThreadSpawnControlPlan(outcome: .refused(error), steps: steps)
  }

  guard let layout = assessThreadSpawnRegionLayout(
    stackSize: options.stackSize, guardSize: options.guardSize, machine: machine)
  else { return refuse(.invalidArgument) }

  steps.append(.inspectJobPolicyAndRealtimeEntitlement)
  guard let precheckCeiling = evidence.precheckJobMaximumQos else {
    return refuse(.invalidArgument)
  }
  guard options.qos <= precheckCeiling else { return refuse(.accessDenied) }
  if options.qos == 5 {
    return refuse(evidence.realtimeEntitled ? .unsupported : .notEntitled)
  }

  steps.append(.inspectThreadSpace)
  guard evidence.threadSpaceBound else { return refuse(.outOfMemory) }

  steps.append(.mintThreadObject)
  guard case .minted(let threadKoid) = evidence.mint else {
    return refuse(evidence.mint == .ownerTerminated ? .badState : .outOfMemory)
  }

  steps.append(.publishDiagnosticName)
  steps.append(.reserveThreadRegion)
  guard case .reserved(let regionBase) = evidence.region else {
    steps.append(.unmintThreadObject)
    return refuse(evidence.region == .invalidArgument ? .invalidArgument : .outOfMemory)
  }

  steps.append(.constructThreadLaunch)
  // A successful reservation is contractually inside the user range with the
  // exact guard/stack/control extents requested. Machine evidence outside
  // that contract is outside this oracle's domain, just as a production
  // machine violating reserveThreadRegion's contract would be. Wrapping
  // arithmetic mirrors the production proof that valid evidence cannot wrap.
  let stackBase = regionBase &+ layout.guardBytes
  let controlBase = stackBase &+ layout.stackBytes

  steps.append(.prepareThreadMachineContext)
  guard evidence.preparation == .ready else {
    steps.append(.unmintThreadObject)
    steps.append(.releaseThreadRegion)
    return refuse(
      evidence.preparation == .invalidArgument ? .invalidArgument : .outOfMemory)
  }

  steps.append(.selectRequestedQos)
  var qos = UInt8(options.qos)
  if let ceiling = evidence.admissionJobMaximumQos, ceiling < qos { qos = ceiling }

  steps.append(.admitThread)
  guard evidence.admission == .added else {
    steps.append(.discardThreadMachineContext)
    steps.append(.releaseThreadRegion)
    return refuse(evidence.admission.refusal ?? .internal)
  }

  let detached = options.flags & 1 != 0
  var handle: UInt64 = 0
  if !detached {
    steps.append(.installThreadHandle)
    guard case .installed(let installed) = evidence.handleInstallation else {
      steps.append(.cancelThreadJoin)
      steps.append(.discardThreadMachineContext)
      steps.append(.releaseThreadRegion)
      return refuse(evidence.handleInstallation.refusal ?? .internal)
    }
    handle = installed
  }

  steps.append(.publishThreadStart)
  guard evidence.start == .started else {
    if !detached { steps.append(.closeInstalledThreadHandle) }
    steps.append(.cancelThreadJoin)
    steps.append(.discardThreadMachineContext)
    steps.append(.releaseThreadRegion)
    return refuse(.badState)
  }
  steps.append(.notifyScheduler)

  return ThreadSpawnControlPlan(
    outcome: .spawned(
      ThreadSpawnControlSuccess(
        handle: handle, threadKoid: threadKoid, initialQos: qos,
        stackBase: stackBase, threadControlBlock: controlBase)),
    steps: steps)
}
