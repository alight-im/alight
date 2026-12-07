/// Saturating energy addition. Battery accounting must never wrap a large
/// cumulative hardware or CPU total into a small negative-looking report;
/// saturation is explicit evidence of the largest representable usage.
@_semantics("tarwin.context.any")
private func schedulerEnergySum(_ a: UInt64, _ b: UInt64) -> UInt64 {
  let (sum, overflow) = a.addingReportingOverflow(b)
  return overflow ? .max : sum
}

/// A driver-reported process-energy source outside the CPU (Tarwin §26.5).
/// The object owner attributes only per-context cumulative counters validated
/// by the driver owner; a whole-device shared counter is not process evidence.
public enum SchedulerEnergyDeviceSource: UInt8, Equatable, Sendable {
  case gpu = 1
  case display = 2
  case radio = 3
}

/// Settled process-energy evidence held by the serialized object owner.
///
/// CPU energy keeps its femtojoule remainder so successive run-book samples
/// do not lose fractions. GPU, display and radio energy are cumulative
/// microjoule reports supplied by trusted per-context driver counters.
@safe
public struct SchedulerEnergyUsage: Equatable, Sendable {
  /// Completed CPU run time attributed to the process, in nanoseconds.
  public private(set) var runtimeNs: UInt64 = 0
  /// CPU run time whose exact frequency was absent from certified energy evidence.
  public private(set) var unmodelledNs: UInt64 = 0
  /// Whole microjoules of exact CPU energy.
  public private(set) var cpuMicrojoules: UInt64 = 0
  /// Sub-microjoule CPU remainder preserved across samples, in femtojoules.
  public private(set) var cpuFemtojoules: UInt64 = 0
  /// GPU energy reported by trusted per-context driver counters.
  public private(set) var gpuMicrojoules: UInt64 = 0
  /// Display energy reported by trusted per-context driver counters.
  public private(set) var displayMicrojoules: UInt64 = 0
  /// Radio energy reported by trusted per-context driver counters.
  public private(set) var radioMicrojoules: UInt64 = 0
  /// Number of bound driver counters lost before a terminal report.
  public private(set) var lostReports: UInt64 = 0

  /// Saturating total across CPU and driver-reported sources.
  @_semantics("tarwin.context.any")
  public var microjoules: UInt64 {
    schedulerEnergySum(
      schedulerEnergySum(cpuMicrojoules, gpuMicrojoules),
      schedulerEnergySum(displayMicrojoules, radioMicrojoules))
  }

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  mutating func absorbCPU(_ delta: SchedulerEnergyAccountDelta) {
    runtimeNs = schedulerEnergySum(runtimeNs, delta.runtimeNs)
    unmodelledNs = schedulerEnergySum(unmodelledNs, delta.unmodelledNs)
    cpuMicrojoules = schedulerEnergySum(cpuMicrojoules, delta.microjoules)
    let unit = UInt64(1_000_000_000)
    let fraction = cpuFemtojoules &+ delta.femtojoules
    cpuMicrojoules = schedulerEnergySum(cpuMicrojoules, fraction / unit)
    cpuFemtojoules = fraction % unit
  }

  @_semantics("tarwin.context.any")
  mutating func addDevice(_ amount: UInt64, source: SchedulerEnergyDeviceSource) {
    switch source {
    case .gpu: gpuMicrojoules = schedulerEnergySum(gpuMicrojoules, amount)
    case .display: displayMicrojoules = schedulerEnergySum(displayMicrojoules, amount)
    case .radio: radioMicrojoules = schedulerEnergySum(radioMicrojoules, amount)
    }
  }

  @_semantics("tarwin.context.any")
  mutating func noteLostReport() {
    lostReports = schedulerEnergySum(lostReports, 1)
  }
}

/// One settled row in the object owner's battery-usage view. `processSlot`
/// is the fixed object-table slot supplied by process composition; the
/// generationed account remains kernel-private proof that the row is not a
/// recycled slot's stale evidence.
public struct SchedulerEnergyAccountReport: Equatable, Sendable {
  /// Generationed kernel-private account identity.
  public let account: SchedulerEnergyAccount
  /// Fixed process-object slot used by battery-usage export.
  public let processSlot: Int
  /// Settled energy evidence at the row's sample boundary.
  public let usage: SchedulerEnergyUsage
  /// Whether open CPU evidence could not be projected exactly. The row is
  /// still yielded with its last committed usage because dropping it would
  /// silently publish a process as zero-energy work.
  public let unavailable: Bool

  @_semantics("tarwin.context.any")
  public init(
    account: SchedulerEnergyAccount, processSlot: Int, usage: SchedulerEnergyUsage,
    unavailable: Bool = false
  ) {
    self.account = account
    self.processSlot = processSlot
    self.usage = usage
    self.unavailable = unavailable
  }
}

/// The usage of one account at one sampling instant, including a read-only
/// projection of CPU intervals still open at that instant when their inverse
/// CPU evidence is coherent.
public struct SchedulerEnergyUsageSample: Equatable, Sendable {
  /// Committed usage plus the exact uncommitted open-interval projection.
  public let usage: SchedulerEnergyUsage
  /// Whether the open-interval projection was unavailable. Usage then
  /// contains only committed evidence and must be presented as a gap, never
  /// as a complete zero-energy or low-energy sample.
  public let unavailable: Bool

  @_semantics("tarwin.context.any")
  public init(usage: SchedulerEnergyUsage, unavailable: Bool) {
    self.usage = usage
    self.unavailable = unavailable
  }
}

/// Counts from one battery-usage scan.
public struct SchedulerEnergyAccountScan: Equatable, Sendable {
  /// Live accounts visited through the intrusive active list.
  public let activeAccounts: Int
  /// Live accounts whose complete usage was sampled and yielded.
  public let sampledAccounts: Int
  /// Live accounts yielded with committed usage but unavailable open-interval
  /// evidence. They are explicit accounting gaps, not dropped rows.
  public let unavailableAccounts: Int

  @_semantics("tarwin.context.any")
  public init(activeAccounts: Int, sampledAccounts: Int, unavailableAccounts: Int = 0) {
    self.activeAccounts = activeAccounts
    self.sampledAccounts = sampledAccounts
    self.unavailableAccounts = unavailableAccounts
  }
}

/// Fixed owner-side state of one process-energy account slot. The caller
/// supplies zero-initialized storage pinned until machine shutdown.
public struct SchedulerEnergyOwnerAccountSlot {
  fileprivate var generation: UInt64 = 0
  fileprivate var usage: SchedulerEnergyUsage?
  fileprivate var activeCounters = 0
  fileprivate var activePrevious = -1
  fileprivate var activeNext = -1

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Fixed owner-side state of one per-context driver counter binding.
public struct SchedulerEnergyCounterSlot {
  fileprivate var generation: UInt64 = 0
  fileprivate var account: SchedulerEnergyAccount?
  fileprivate var source: SchedulerEnergyDeviceSource = .gpu
  fileprivate var sequence: UInt64 = 0
  fileprivate var total: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Kernel-private identity of one bound driver-report counter. Wire or
/// driver-slot identifiers never substitute for this generationed proof.
public struct SchedulerEnergyCounter: Equatable, Sendable {
  /// Identity of the owner book that issued the counter token.
  public let book: UInt64
  /// Generation of the fixed counter slot when the binding was opened.
  public let generation: UInt64
  /// Fixed owner-side counter slot.
  public let slot: Int

  @_semantics("tarwin.context.any")
  public init(book: UInt64, generation: UInt64, slot: Int) {
    self.book = book
    self.generation = generation
    self.slot = slot
  }
}

/// The serialized object-owner side of scheduler-native process-energy
/// accounting.
///
/// Dispatch CPUs write only the atomic cells of `SchedulerEnergyRunBook`.
/// This owner runs outside that preemption-off path: it opens generationed
/// process accounts, absorbs completed CPU intervals into settled usage,
/// attributes trusted per-context GPU/display/radio reports, scans only the
/// intrusive list of live accounts, and closes an account only after the run
/// book proves no CPU can still bind its generation. Instant battery-usage
/// forms additionally project intervals still open on CPUs at one serialized
/// scheduler-Monotonic instant; that projection is read-only evidence, never
/// a second commitment of the same run.
///
/// The owner is deliberately single serialized object-graph state. It never
/// takes a lock itself and never scans empty capacity for reporting. Its
/// storage is fixed and caller-pinned; a malformed slot, generation rollover,
/// live CPU run, live driver binding or recycled identity refuses the
/// operation rather than manufacturing continuity.
@safe
public struct SchedulerEnergyAccountOwner: ~Copyable, @unchecked Sendable {
  private static var slotBits: UInt64 { 24 }
  private static var slotLimit: Int { 1 << 24 }
  private static var maximumPageGeneration: UInt64 { (1 << 40) - 1 }

  private let book: UInt64
  private let accountCount: Int
  private let counterCount: Int
  private let accounts: UnsafeMutableBufferPointer<SchedulerEnergyOwnerAccountSlot>
  private let counters: UnsafeMutableBufferPointer<SchedulerEnergyCounterSlot>
  private let runs: SchedulerEnergyRunBook
  private var activeHead = -1
  private var activeTail = -1
  /// Number of currently open process-energy accounts in the intrusive live list.
  public private(set) var activeAccountCount = 0

  /// Number of process accounts the pinned owner table can hold.
  @_semantics("tarwin.context.any")
  public var accountCapacity: Int { accountCount }

  /// Compose the owner over zero-state caller-pinned account and counter
  /// tables plus a fresh scheduler run book. Nil means identity, count or
  /// initial state is not exact. All storage must remain pinned and serialized
  /// with this owner until machine shutdown.
  // Invariant: The caller passes buffers valid for their counts, exclusively
  // owned by this object for its lifetime. Every element is checked before
  // the buffers are retained; later indexes are checked against buffer counts
  // or were inserted by the owner under the same serialization.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    id: UInt64,
    accounts: UnsafeMutableBufferPointer<SchedulerEnergyOwnerAccountSlot>,
    counters: UnsafeMutableBufferPointer<SchedulerEnergyCounterSlot>,
    runs: SchedulerEnergyRunBook
  ) {
    guard id != 0, accounts.count > 0, runs.id == id,
      runs.accountCount >= accounts.count, runs.isFresh
    else { return nil }
    for index in accounts.indices {
      let slot = unsafe accounts[index]
      guard slot.generation == 0, slot.usage == nil, slot.activeCounters == 0,
        slot.activePrevious == -1, slot.activeNext == -1
      else { return nil }
    }
    for index in counters.indices {
      let counter = unsafe counters[index]
      guard counter.generation == 0, counter.account == nil, counter.sequence == 0,
        counter.total == 0
      else { return nil }
    }
    book = id
    accountCount = accounts.count
    counterCount = counters.count
    unsafe self.accounts = unsafe accounts
    unsafe self.counters = unsafe counters
    self.runs = runs
  }

  // Invariant: `slot` was range-checked or came from the intrusive list,
  // which only stores indexes inserted after range validation.
  @_semantics("tarwin.context.any")
  private mutating func linkAccount(_ slot: Int) {
    unsafe accounts[slot].activePrevious = activeTail
    unsafe accounts[slot].activeNext = -1
    if activeTail >= 0 {
      unsafe accounts[activeTail].activeNext = slot
    } else {
      activeHead = slot
    }
    activeTail = slot
    activeAccountCount += 1
  }

  // Invariant: as `linkAccount`; both neighbors are list entries written by
  // this same serialized owner.
  @_semantics("tarwin.context.any")
  private mutating func unlinkAccount(_ slot: Int) {
    let previous = unsafe accounts[slot].activePrevious
    let next = unsafe accounts[slot].activeNext
    if previous >= 0 {
      unsafe accounts[previous].activeNext = next
    } else {
      activeHead = next
    }
    if next >= 0 {
      unsafe accounts[next].activePrevious = previous
    } else {
      activeTail = previous
    }
    unsafe accounts[slot].activePrevious = -1
    unsafe accounts[slot].activeNext = -1
    activeAccountCount -= 1
  }

  // Invariant: `slot` is checked by callers before use. The run book owns
  // the atomic cell; this owner only moves completed evidence into its
  // serialized usage object.
  @_semantics("tarwin.context.any")
  private mutating func absorb(_ slot: Int) {
    guard let delta = runs.drainAccount(slot: slot),
      var usage = unsafe accounts[slot].usage
    else { return }
    usage.absorbCPU(delta)
    unsafe accounts[slot].usage = usage
  }

  @_semantics("tarwin.context.any")
  private func live(_ account: SchedulerEnergyAccount) -> Bool {
    guard account.book == book, account.slot >= 0, account.slot < accountCount else { return false }
    let slot = unsafe accounts[account.slot]
    return slot.generation == account.generation && slot.usage != nil
  }

  /// Open the process-energy account for the object owner's fixed process
  /// slot. Slots at or above 2^24 are refused because the battery-usage
  /// paging cursor packs a slot into 24 bits. The generation is incremented
  /// before publication, so recycling a slot can never reuse a live token.
  // Invariant: `slot` is range-checked before owner and run-book mutation.
  @_semantics("tarwin.context.any")
  public mutating func openProcess(at slot: Int) -> SchedulerEnergyAccount? {
    guard slot >= 0, slot < Self.slotLimit, slot < accountCount else { return nil }
    let current = unsafe accounts[slot]
    guard current.usage == nil, current.generation < Self.maximumPageGeneration
    else { return nil }
    let generation = current.generation + 1
    guard runs.openAccount(slot: slot, generation: generation) != nil else { return nil }
    unsafe accounts[slot].generation = generation
    unsafe accounts[slot].usage = SchedulerEnergyUsage()
    linkAccount(slot)
    return SchedulerEnergyAccount(book: book, generation: generation, slot: slot)
  }

  /// Drain every CPU interval completed since the previous sample into the
  /// account's settled usage. Intervals still open on a CPU remain in the
  /// run book until that CPU reaches a dispatch, frequency or explicit
  /// settlement boundary; they are never estimated here. Battery-usage export
  /// uses the `at` form when it needs one complete instant rather than a
  /// committed-history sample.
  // Invariant: token identity is checked before the account cell is drained.
  @_semantics("tarwin.context.any")
  public mutating func sample(_ account: SchedulerEnergyAccount) -> SchedulerEnergyUsage? {
    guard live(account) else { return nil }
    absorb(account.slot)
    return unsafe accounts[account.slot].usage
  }

  /// Sample one account at the scheduler-Monotonic instant `now`, including
  /// the exact intervals still open on CPUs bound to it. The projection is
  /// read-only: committed completed intervals are absorbed into the owner,
  /// while open time remains in the run book and is charged once at its real
  /// boundary. Repeated sampling therefore moves the same open interval
  /// forward but never double-commits it.
  ///
  /// The caller must serialize this operation with every scheduler run-book
  /// boundary mutation, normally by holding the machine-wide scheduler lock
  /// for one bounded page or scan. The cost is the account's bound CPUs, not
  /// machine CPU count. A contradictory inverse list or reversed cursor
  /// yields committed usage with `unavailable` set rather than a falsely
  /// complete row.
  // Invariant: token identity is checked before the account cell is drained
  // or its inverse CPU list is read.
  @_semantics("tarwin.context.any")
  public mutating func sample(
    _ account: SchedulerEnergyAccount, at now: UInt64
  ) -> SchedulerEnergyUsageSample? {
    guard live(account) else { return nil }
    absorb(account.slot)
    guard var usage = unsafe accounts[account.slot].usage else { return nil }
    guard let projection = runs.projectOpenIntervals(account, at: now) else { return nil }
    switch projection {
    case .exact(let open):
      usage.absorbCPU(open)
      return SchedulerEnergyUsageSample(usage: usage, unavailable: false)
    case .unavailable:
      return SchedulerEnergyUsageSample(usage: usage, unavailable: true)
    }
  }

  /// Sample every open account's committed history. Cost is proportional to
  /// live accounts, not fixed table capacity or recycled process history.
  /// `yield` is serialized with the owner and must not mutate it. Use the
  /// `at` form for battery-usage rows that must include open CPU intervals.
  // Invariant: The intrusive list is advanced before `yield`, so a yielded
  // row cannot corrupt the owner's traversal even if the consumer stores it.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func sampleActiveAccounts(
    yield: (SchedulerEnergyAccountReport) -> Void
  ) -> SchedulerEnergyAccountScan {
    var active = 0
    var sampled = 0
    var slot = activeHead
    while slot >= 0 {
      let current = slot
      slot = unsafe accounts[current].activeNext
      guard unsafe accounts[current].usage != nil else { continue }
      active += 1
      let account = SchedulerEnergyAccount(
        book: book, generation: unsafe accounts[current].generation, slot: current)
      if let usage = sample(account) {
        sampled += 1
        yield(SchedulerEnergyAccountReport(account: account, processSlot: current, usage: usage))
      }
    }
    return SchedulerEnergyAccountScan(activeAccounts: active, sampledAccounts: sampled)
  }

  /// Sample every open account at one scheduler-Monotonic instant, including
  /// read-only projections of still-open CPU intervals. Cost is proportional
  /// to live accounts and the CPUs actually bound to them; capacity, empty
  /// slots and closed history are never visited. Unavailable rows are yielded
  /// with their committed usage and counted separately so battery reporting
  /// can surface the accounting gap rather than silently dropping energy.
  ///
  /// The caller must serialize the scan with every scheduler run-book
  /// boundary mutation. `yield` is serialized with the owner and must not
  /// mutate it.
  // Invariant: as `sampleActiveAccounts`; projection serialization is the
  // caller's machine-wide scheduler serialization documented on `sample`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func sampleActiveAccounts(
    at now: UInt64, yield: (SchedulerEnergyAccountReport) -> Void
  ) -> SchedulerEnergyAccountScan {
    var active = 0
    var sampled = 0
    var unavailable = 0
    var slot = activeHead
    while slot >= 0 {
      let current = slot
      slot = unsafe accounts[current].activeNext
      guard unsafe accounts[current].usage != nil else { continue }
      active += 1
      let account = SchedulerEnergyAccount(
        book: book, generation: unsafe accounts[current].generation, slot: current)
      if let sample = sample(account, at: now) {
        if sample.unavailable { unavailable += 1 } else { sampled += 1 }
        yield(SchedulerEnergyAccountReport(
          account: account, processSlot: current, usage: sample.usage,
          unavailable: sample.unavailable))
      } else if let held = unsafe accounts[current].usage {
        unavailable += 1
        yield(SchedulerEnergyAccountReport(
          account: account, processSlot: current, usage: held, unavailable: true))
      }
    }
    return SchedulerEnergyAccountScan(
      activeAccounts: active, sampledAccounts: sampled, unavailableAccounts: unavailable)
  }

  /// One page of open accounts' committed history, oldest first. Zero is
  /// the first cursor. A nonzero cursor packs the generation in its high 40
  /// bits and process slot in its low 24; a recycled or closed cursor returns
  /// nil so the exporter restarts rather than silently skipping rows. The
  /// result is the next cursor, or zero at the end. Cost is the page's rows,
  /// never capacity. Use the `at` form for battery-usage export.
  // Invariant: Cursor slot and generation are validated before following the
  // intrusive link. Every yielded row is sampled through the live token path.
  @_semantics("tarwin.context.any")
  public mutating func accounts(
    after cursor: UInt64, limit: Int, yield: (SchedulerEnergyAccountReport) -> Void
  ) -> UInt64? {
    guard limit > 0 else { return nil }
    var slot = activeHead
    if cursor != 0 {
      let cursorSlot = Int(cursor & 0xff_ffff)
      let cursorGeneration = cursor >> Self.slotBits
      guard cursorSlot < accountCount else { return nil }
      let cursorState = unsafe accounts[cursorSlot]
      guard cursorState.generation == cursorGeneration, cursorState.usage != nil
      else { return nil }
      slot = cursorState.activeNext
    }
    var last = cursor
    var yielded = 0
    while slot >= 0, yielded < limit {
      let current = slot
      slot = unsafe accounts[current].activeNext
      let generation = unsafe accounts[current].generation
      let account = SchedulerEnergyAccount(book: book, generation: generation, slot: current)
      if let usage = sample(account) {
        yield(SchedulerEnergyAccountReport(account: account, processSlot: current, usage: usage))
      }
      last = (generation << Self.slotBits) | UInt64(current)
      yielded += 1
    }
    return slot >= 0 ? last : 0
  }

  /// One page of open accounts at one scheduler-Monotonic instant, oldest
  /// first, for battery-usage export. Every row on the page uses the same
  /// instant and includes the read-only projection of CPU intervals still
  /// open then. A row whose inverse CPU evidence is contradictory is yielded
  /// with `unavailable` and its committed usage; it is never dropped, because
  /// a missing row would silently look like zero-energy work.
  ///
  /// Cursor shape and stale-cursor refusal are exactly those of the committed
  /// history form. Cost is the page's rows plus only the CPUs bound to those
  /// rows, never process-table capacity, machine CPU count or closed history.
  /// The caller must serialize the page with scheduler run-book boundary
  /// mutation, normally through the machine-wide scheduler lock.
  // Invariant: as `accounts`; every inverse CPU link is validated by the run
  // book before use.
  @_semantics("tarwin.context.any")
  public mutating func accounts(
    after cursor: UInt64, limit: Int, at now: UInt64,
    yield: (SchedulerEnergyAccountReport) -> Void
  ) -> UInt64? {
    guard limit > 0 else { return nil }
    var slot = activeHead
    if cursor != 0 {
      let cursorSlot = Int(cursor & 0xff_ffff)
      let cursorGeneration = cursor >> Self.slotBits
      guard cursorSlot < accountCount else { return nil }
      let cursorState = unsafe accounts[cursorSlot]
      guard cursorState.generation == cursorGeneration, cursorState.usage != nil
      else { return nil }
      slot = cursorState.activeNext
    }
    var last = cursor
    var yielded = 0
    while slot >= 0, yielded < limit {
      let current = slot
      slot = unsafe accounts[current].activeNext
      let generation = unsafe accounts[current].generation
      let account = SchedulerEnergyAccount(book: book, generation: generation, slot: current)
      if let sample = sample(account, at: now) {
        yield(SchedulerEnergyAccountReport(
          account: account, processSlot: current, usage: sample.usage,
          unavailable: sample.unavailable))
      } else if let held = unsafe accounts[current].usage {
        yield(SchedulerEnergyAccountReport(
          account: account, processSlot: current, usage: held, unavailable: true))
      }
      last = (generation << Self.slotBits) | UInt64(current)
      yielded += 1
    }
    return slot >= 0 ? last : 0
  }

  /// Bind one trusted per-context cumulative driver counter to a live
  /// process account. `baseline` is the counter value at binding and is not
  /// itself charged. A shared whole-device counter must never be passed as
  /// per-process evidence.
  // Invariant: Both indexes and account identity are checked before either
  // owner cell is mutated; the counter generation changes only on success.
  @_semantics("tarwin.context.any")
  public mutating func bindCounter(
    at slot: Int, for account: SchedulerEnergyAccount,
    source: SchedulerEnergyDeviceSource, baseline: UInt64
  ) -> SchedulerEnergyCounter? {
    guard live(account), slot >= 0, slot < counterCount else { return nil }
    let counter = unsafe counters[slot]
    guard counter.account == nil, counter.generation != .max else { return nil }
    let generation = counter.generation + 1
    unsafe counters[slot].generation = generation
    unsafe counters[slot].account = account
    unsafe counters[slot].source = source
    unsafe counters[slot].sequence = 0
    unsafe counters[slot].total = baseline
    unsafe accounts[account.slot].activeCounters += 1
    return SchedulerEnergyCounter(book: book, generation: generation, slot: slot)
  }

  @_semantics("tarwin.context.any")
  private func liveCounter(_ counter: SchedulerEnergyCounter) -> Bool {
    guard counter.book == book, counter.slot >= 0, counter.slot < counterCount else { return false }
    let slot = unsafe counters[counter.slot]
    return slot.generation == counter.generation && slot.account != nil
  }

  /// Add the monotonically cumulative driver report since the prior accepted
  /// report. Sequence numbers must advance and cumulative energy must not
  /// regress; malformed evidence is left for a later valid report rather than
  /// being folded or destroying the binding.
  // Invariant: Counter and account generation are both validated before the
  // cumulative difference is committed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func report(
    _ counter: SchedulerEnergyCounter, sequence: UInt64, cumulativeMicrojoules: UInt64
  ) -> Bool {
    guard liveCounter(counter) else { return false }
    let state = unsafe counters[counter.slot]
    guard sequence > state.sequence, cumulativeMicrojoules >= state.total,
      let account = state.account, live(account),
      var usage = unsafe accounts[account.slot].usage
    else { return false }
    usage.addDevice(cumulativeMicrojoules - state.total, source: state.source)
    unsafe accounts[account.slot].usage = usage
    unsafe counters[counter.slot].sequence = sequence
    unsafe counters[counter.slot].total = cumulativeMicrojoules
    return true
  }

  /// Fold one terminal report exactly once and unbind the counter. A
  /// malformed terminal report leaves the binding live so close cannot
  /// silently discard the missing energy.
  // Invariant: Unbinding happens only after `report` commits the terminal
  // cumulative value under the same serialized owner.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func finish(
    _ counter: SchedulerEnergyCounter, sequence: UInt64, cumulativeMicrojoules: UInt64
  ) -> Bool {
    guard report(counter, sequence: sequence, cumulativeMicrojoules: cumulativeMicrojoules)
    else { return false }
    if let account = unsafe counters[counter.slot].account {
      unsafe accounts[account.slot].activeCounters -= 1
    }
    unsafe counters[counter.slot].account = nil
    return true
  }

  /// Unbind a counter whose driver reports are lost. The energy gap is exact
  /// evidence: battery reporting can surface `lostReports` rather than
  /// treating the process as zero-energy work.
  // Invariant: The live generationed token is required before either the
  // account loss count or the inverse binding count is changed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func lost(_ counter: SchedulerEnergyCounter) -> Bool {
    guard liveCounter(counter), let account = unsafe counters[counter.slot].account,
      live(account), var usage = unsafe accounts[account.slot].usage
    else { return false }
    usage.noteLostReport()
    unsafe accounts[account.slot].usage = usage
    unsafe accounts[account.slot].activeCounters -= 1
    unsafe counters[counter.slot].account = nil
    return true
  }

  /// Close the open account at a process slot and answer its final settled
  /// usage. Nil means no open account, a live driver binding or a CPU still
  /// running for the account. The object owner must archive the answer before
  /// recycling the process slot.
  // Invariant: Retirement closes the run-book generation before final drain;
  // once no CPU remains bound, every completed interval is already in its
  // atomic cell because unbinding happens after the dispatch charge.
  @_semantics("tarwin.context.any")
  public mutating func closeProcess(at slot: Int) -> SchedulerEnergyUsage? {
    guard slot >= 0, slot < accountCount else { return nil }
    let state = unsafe accounts[slot]
    guard state.usage != nil else { return nil }
    return close(SchedulerEnergyAccount(book: book, generation: state.generation, slot: slot))
  }

  /// Close one generationed account and answer its final settled usage.
  /// Retirement is fail-closed while any CPU still owns a run or any driver
  /// counter remains bound. A recycled token cannot close the new generation.
  // Invariant: as `closeProcess`; the account is unlinked only after the run
  // book has refused all future binds and the final atomic cell was absorbed.
  @_semantics("tarwin.context.any")
  public mutating func close(_ account: SchedulerEnergyAccount) -> SchedulerEnergyUsage? {
    guard live(account), unsafe accounts[account.slot].activeCounters == 0,
      runs.retireAccount(slot: account.slot)
    else { return nil }
    absorb(account.slot)
    let final = unsafe accounts[account.slot].usage
    unlinkAccount(account.slot)
    unsafe accounts[account.slot].usage = nil
    return final
  }
}
