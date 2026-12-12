/// How much of one adapter one driver recovery replaces (Tarwin.md
/// section 22.10 rule 1). Recovery begins at the narrowest scope the
/// hardware can honestly isolate and only ever widens: a context recovery
/// that cannot be contained becomes an engine recovery, and an engine
/// recovery that cannot be contained becomes a device recovery. It never
/// narrows, because work already failed for the wider scope cannot be
/// unfailed.
public enum KMetalRecoveryScope: UInt8, Equatable {
  case context = 1
  case engine = 2
  case device = 3
}

/// The ordered stages of one driver recovery (Tarwin.md section 22.10
/// rule 1). The order is the specification's: quarantine before timeline
/// failure, timeline failure before the three drains, the drains before
/// the last client indication, and no fresh epoch before every affected
/// client has been told. A stage whose evidence once reported completion
/// is never polled again for the same recovery generation.
public enum KMetalRecoveryStage: UInt8, Equatable {
  /// Affected memory and completions are quarantined: admission of new
  /// work for the affected scope has stopped and no completion of it can
  /// still be reported successful.
  case quarantine = 0
  /// Every live execution of the affected scope has been terminally failed
  /// exactly once, preserving positive command evidence; the signals of
  /// unfinished work carry failure, never success.
  case failTimelines = 1
  /// GPU execution and device visibility of the affected work drained.
  case drainGpu = 2
  /// CPU visibility and driver-private copies of it drained.
  case drainCpu = 3
  /// Scanout and compositor references of it drained.
  case drainScanout = 4
  /// Every affected client received its explicit reset or loss indication.
  case indicate = 5
  /// The replacement epoch may be bound, or a context recovery may
  /// complete. Terminal for the composition; a removed device never
  /// reaches it.
  case rebind = 6
}

/// What one recovery's indication stage still owes.
public enum KMetalRecoveryIndication: Equatable {
  /// No recovery is in progress, or its indication stage is not yet due.
  case quiet
  /// The stage is waiting for drain evidence before indications matter.
  case draining(KMetalRecoveryStage)
  /// Clients are still owed the indication; the family delivers through
  /// its client connections and closes withdraw the rest.
  case indicating
  /// Every indication obligation is reconciled; rebind may proceed.
  case ready
}

/// What one failure attempt of one registered execution came to. The
/// distinction between `.terminal` and `.failed` is ownership truth the
/// recovery depends on: work that finished before the recovery began has
/// ordinary object lifetime, while work the recovery failed carries
/// quarantined memory and completions whose drain the rebind waits for.
public enum KMetalRecoveryFailureVerdict: UInt8, Equatable {
  /// The execution reached terminal ownership before or without this
  /// pass — it completed positively, or a narrower scope of this same
  /// recovery generation already failed it. Nothing is owed for it beyond
  /// the ordinary object lifetime.
  case terminal = 1
  /// This pass performed the failure: positive command evidence was
  /// preserved, unfinished work was terminally failed exactly once and
  /// its quarantined references must drain before the recovery completes.
  case failed = 2
  /// The family could not yet fail the execution. The stage stays open;
  /// a pending execution is never retried in place as work, only failed
  /// in a later pass.
  case pending = 3
}

/// Fixed caller-owned registration of one live execution for recovery
/// ownership. The driver service registers a ticket when the execution
/// engine admits it and unregisters it when the engine retires the drained
/// slot. While registered, the execution is chained by its family-local
/// context index and engine index, so a recovery visits exactly the live
/// work of the scope it affects rather than scanning unrelated executions
/// or retired history.
public struct KMetalRecoveryExecutionSlot {
  internal var live = false
  internal var ticket: UInt64 = 0
  internal var contextIndex: Int32 = -1
  internal var engineIndex: Int32 = -1
  internal var hashNext: Int32 = -1
  internal var contextNext: Int32 = -1
  internal var engineNext: Int32 = -1
  /// The recovery generation that already accounted for this execution.
  /// Accounting is exactly once per generation; escalation re-fails
  /// nothing.
  internal var failureGeneration: UInt64 = 0
  /// The recovery generation whose own failure of this execution still
  /// owes drained references, or zero when no such failure is outstanding.
  /// Only work the recovery itself failed carries this mark: positively
  /// completed work never blocks a rebind.
  internal var drainGeneration: UInt64 = 0

  public init() {}
}

/// The driver-side recovery composition of Tarwin.md section 22.10 rule 1
/// for one serialized adapter service.
///
/// The execution engine, the context table and the adapter epoch already
/// carry the exact pieces: the engine fails one execution exactly once
/// preserving positive evidence, the adapter epoch ends admission and
/// counts owed indications, and the context table delivers them. What the
/// specification additionally requires is a composition property: the
/// stages happen in their one order, no execution of the affected scope
/// escapes failure, no execution outside it is failed, escalation only
/// widens, and the fresh epoch is never bound early. This object is that
/// composition.
///
/// Storage is caller-owned and fixed. Registration is direct hash-indexed
/// by ticket, and the affected executions of a context or engine scope are
/// chained intrusively, so a recovery costs in proportion to the live work
/// it must fail and never scans retired history. The family-local context
/// and engine indices are the service's own small indices (context slot
/// indices and engine ordinals); they are composition addressing, never
/// client-visible identity.
///
/// The coordinator is deliberately hook-driven for the operations only a
/// family can perform: `failExecution` routes one ticket to the owning
/// engine's `drainForReset` (or, for a whole-device power loss, the
/// engine's `powerLost`), and the drain evidence polls are the family's
/// honest completion knowledge. Everything the specification orders
/// portable — the stage order, exact-once failure, escalation widening,
/// indication-before-rebind — is enforced here rather than re-decided per
/// family.
public struct KMetalRecoveryCoordinator: ~Copyable {
  private static let hashMultiplier: UInt64 = 0x9E37_79B9_7F4A_7C15

  private enum State: Equatable { case quiet, recovering, lost }

  private let slots: UnsafeMutableBufferPointer<KMetalRecoveryExecutionSlot>
  private let hashHeads: UnsafeMutableBufferPointer<Int32>
  private let contextHeads: UnsafeMutableBufferPointer<Int32>
  private let engineHeads: UnsafeMutableBufferPointer<Int32>
  private var freeHead: Int32 = -1
  /// Live registered executions.
  public private(set) var count = 0

  private var state = State.quiet
  private var stage = KMetalRecoveryStage.quarantine
  /// Stages whose drain evidence already reported completion in this
  /// generation; they are never polled again.
  private var completedStages: UInt8 = 0
  public private(set) var scope: KMetalRecoveryScope?
  private var targetContext: Int32 = -1
  private var targetEngine: Int32 = -1
  private var reconstructible = false
  private var removed = false
  /// Recovery generation, advanced by every begin and escalation so exact
  /// once-failure survives scope widening.
  private var generation: UInt64 = 0
  /// Registered executions of the affected scope not yet failed in this
  /// generation.
  public private(set) var pendingFailures = 0
  /// Live executions whose recovery failure still owes drained references.
  /// Incremented only when the family answers `.failed` for a slot with no
  /// outstanding obligation and decremented exactly at unregistration, so
  /// the rebind check is constant-time rather than a scan of the storage.
  public private(set) var outstandingDrains = 0
  /// Whether the family's indication delivery for this generation has
  /// reconciled. The adapter epoch counts owed indications itself for
  /// engine and device recoveries; this flag is the context-scope half,
  /// where the one affected client must be told before the recovery
  /// completes even though the device epoch continues.
  private var indicationReconciled = false

  /// Construct the coordinator over fixed pristine storage.
  ///
  /// `slots` bounds simultaneously live registered executions.
  /// `hashHeads` must be a nonzero power-of-two count of `-1`-filled cells
  /// and is sized by the family for its execution concurrency.
  /// `contextHeads` is indexed by the family-local context index and must
  /// cover every context slot the service's context table can hand out;
  /// `engineHeads` one cell per execution engine of the adapter. All head
  /// cells begin at `-1`.
  public init?(
    slots: UnsafeMutableBufferPointer<KMetalRecoveryExecutionSlot>,
    hashHeads: UnsafeMutableBufferPointer<Int32>,
    contextHeads: UnsafeMutableBufferPointer<Int32>,
    engineHeads: UnsafeMutableBufferPointer<Int32>
  ) {
    guard !slots.isEmpty, slots.count <= 1 << 16,
      !hashHeads.isEmpty, hashHeads.count & (hashHeads.count - 1) == 0,
      !contextHeads.isEmpty, !engineHeads.isEmpty, engineHeads.count <= 256
    else { return nil }
    for index in slots.indices where slots[index].live { return nil }
    for index in hashHeads.indices where hashHeads[index] != -1 { return nil }
    for index in contextHeads.indices where contextHeads[index] != -1 { return nil }
    for index in engineHeads.indices where engineHeads[index] != -1 { return nil }
    self.slots = slots
    self.hashHeads = hashHeads
    self.contextHeads = contextHeads
    self.engineHeads = engineHeads
    for index in slots.indices {
      slots[index].hashNext = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    freeHead = 0
  }

  private func hashHome(_ ticket: UInt64) -> Int {
    Int((ticket &* Self.hashMultiplier) & UInt64(hashHeads.count - 1))
  }

  private func index(of ticket: UInt64) -> Int? {
    var cursor = hashHeads[hashHome(ticket)]
    while cursor >= 0 {
      let index = Int(cursor)
      if slots[index].ticket == ticket { return index }
      cursor = slots[index].hashNext
    }
    return nil
  }

  /// Register one execution the engine admitted, before it can complete or
  /// fault. `contextIndex` and `engineIndex` are the family-local indices
  /// the recovery chains are built over; they must be inside the head
  /// storage supplied at construction. False when storage is full or the
  /// ticket is already registered: an unregistered execution is one no
  /// recovery can fail exactly, so admission must then be refused rather
  /// than recovered approximately.
  @discardableResult
  public mutating func enrollExecution(
    ticket: UInt64, contextIndex: Int, engineIndex: Int
  ) -> Bool {
    guard ticket != 0, freeHead >= 0,
      contextIndex >= 0, contextIndex < contextHeads.count,
      engineIndex >= 0, engineIndex < engineHeads.count,
      self.index(of: ticket) == nil
    else { return false }
    let index = Int(freeHead)
    freeHead = slots[index].hashNext
    slots[index].live = true
    slots[index].ticket = ticket
    slots[index].contextIndex = Int32(contextIndex)
    slots[index].engineIndex = Int32(engineIndex)
    slots[index].failureGeneration = 0
    slots[index].drainGeneration = 0
    let home = hashHome(ticket)
    slots[index].hashNext = hashHeads[home]
    hashHeads[home] = Int32(index)
    slots[index].contextNext = contextHeads[contextIndex]
    contextHeads[contextIndex] = Int32(index)
    slots[index].engineNext = engineHeads[engineIndex]
    engineHeads[engineIndex] = Int32(index)
    count += 1
    return true
  }

  private mutating func unlinkHash(index: Int) {
    let home = hashHome(slots[index].ticket)
    var cursor = hashHeads[home]
    var previous: Int32 = -1
    while cursor >= 0 {
      if cursor == Int32(index) {
        if previous >= 0 {
          slots[Int(previous)].hashNext = slots[index].hashNext
        } else {
          hashHeads[home] = slots[index].hashNext
        }
        return
      }
      previous = cursor
      cursor = slots[Int(cursor)].hashNext
    }
  }

  private mutating func unlinkChain(
    heads: UnsafeMutableBufferPointer<Int32>, head: Int, index: Int, isContext: Bool
  ) {
    var cursor = heads[head]
    var previous: Int32 = -1
    while cursor >= 0 {
      let next = isContext ? slots[Int(cursor)].contextNext : slots[Int(cursor)].engineNext
      if cursor == Int32(index) {
        let following = isContext ? slots[index].contextNext : slots[index].engineNext
        if previous >= 0 {
          if isContext {
            slots[Int(previous)].contextNext = following
          } else {
            slots[Int(previous)].engineNext = following
          }
        } else {
          heads[head] = following
        }
        return
      }
      previous = cursor
      cursor = next
    }
  }

  /// Unregister one execution whose engine slot reached terminal ownership
  /// and was retired. Exactly once per registration.
  @discardableResult
  public mutating func retireExecution(ticket: UInt64) -> Bool {
    guard let index = index(of: ticket) else { return false }
    unlinkHash(index: index)
    unlinkChain(
      heads: contextHeads, head: Int(slots[index].contextIndex), index: index, isContext: true)
    unlinkChain(
      heads: engineHeads, head: Int(slots[index].engineIndex), index: index, isContext: false)
    if slots[index].drainGeneration != 0, outstandingDrains != 0 {
      outstandingDrains -= 1
    }
    slots[index] = KMetalRecoveryExecutionSlot()
    slots[index].hashNext = freeHead
    freeHead = Int32(index)
    count -= 1
    return true
  }

  /// Whether `ticket` is currently registered for recovery ownership.
  /// Admission and retirement compositions use this as a same-owner
  /// preflight; it is exact registration evidence, never a client-visible
  /// liveness proof of the execution engine.
  public func containsExecution(ticket: UInt64) -> Bool { index(of: ticket) != nil }

  /// Whether a recovery is in progress for any scope.
  public var isRecovering: Bool { state == .recovering }
  /// Whether the device was removed; terminal, never rebinds.
  public var isLost: Bool { state == .lost }
  /// The stage the next `advance` pass works on.
  public var currentStage: KMetalRecoveryStage? {
    state == .recovering ? stage : nil
  }

  /// Whether execution admission for `contextIndex`/`engineIndex` is
  /// quarantined by the recovery in progress. The engine's own epoch
  /// validation is the primary admission boundary; this query exists so a
  /// service can quarantine a context before its client-visible objects
  /// have all been closed, and so a family can refuse work for a scope
  /// whose drain has not finished even where its hardware would physically
  /// accept the command.
  public func quarantined(contextIndex: Int, engineIndex: Int) -> Bool {
    guard state == .recovering, let scope else { return false }
    switch scope {
    case .device: return true
    case .engine: return engineIndex == Int(targetEngine)
    case .context: return contextIndex == Int(targetContext)
    }
  }

  /// Whether ``begin`` would accept exactly these recovery facts now.
  ///
  /// Compositions that also end an adapter epoch use this query before
  /// performing that one-way epoch transition. The check is meaningful on
  /// the same serialized owner immediately before ``begin``; it is not a
  /// reservation and never substitutes for the mutation-time validation.
  public func canBegin(
    scope requested: KMetalRecoveryScope,
    report: KMetalFaultReport,
    contextIndex: Int = -1,
    engineIndex: Int = -1
  ) -> Bool {
    guard state == .quiet else { return false }
    let honestFloor: KMetalRecoveryScope
    switch report.recoveryScope {
    case .command, .queue, .context: honestFloor = .context
    case .engine: honestFloor = .engine
    case .device: honestFloor = .device
    }
    guard requested.rawValue >= honestFloor.rawValue else { return false }
    if requested == .context {
      guard contextIndex >= 0, contextIndex < contextHeads.count else { return false }
    }
    if requested != .device {
      guard engineIndex >= 0, engineIndex < engineHeads.count else { return false }
    }
    return true
  }

  /// Begin a recovery from one validated fault report and the honest
  /// hardware isolation scope the driver chose. `scope` is never narrower
  /// than the report's `recoveryScope`; the hardware may always isolate
  /// less than the report names, never more. `contextIndex` must name the
  /// affected context for a context recovery and `engineIndex` the
  /// affected engine for context and engine recoveries. `reconstructible`
  /// is the family's evidence that hardware state can be rebuilt exactly;
  /// it decides what clients are told, never whether they are told.
  ///
  /// Nothing is failed and no drain is polled here: the stages run only
  /// through ``advance(failExecution:drainComplete:)``, so a caller cannot
  /// skip the order by constructing the recovery and forgetting it.
  @discardableResult
  public mutating func begin(
    scope requested: KMetalRecoveryScope,
    report: KMetalFaultReport,
    contextIndex: Int = -1,
    engineIndex: Int = -1,
    reconstructible: Bool
  ) -> Bool {
    guard canBegin(
      scope: requested, report: report,
      contextIndex: contextIndex, engineIndex: engineIndex)
    else { return false }
    state = .recovering
    stage = .quarantine
    completedStages = 0
    scope = requested
    targetContext = requested == .context ? Int32(contextIndex) : -1
    targetEngine = requested == .device ? -1 : Int32(engineIndex)
    self.reconstructible = reconstructible
    generation &+= 1
    pendingFailures = 0
    indicationReconciled = false
    return true
  }

  /// Whether ``escalate(to:contextIndex:engineIndex:reconstructible:)``
  /// would accept exactly this wider scope now. Like ``canBegin`` this is
  /// composition evidence on one serialized owner, not a reservation.
  public func canEscalate(
    to wider: KMetalRecoveryScope,
    contextIndex: Int = -1,
    engineIndex: Int = -1
  ) -> Bool {
    guard state == .recovering, let current = scope, wider.rawValue > current.rawValue
    else { return false }
    if wider == .context {
      guard contextIndex >= 0, contextIndex < contextHeads.count else { return false }
    }
    if wider != .device {
      guard engineIndex >= 0, engineIndex < engineHeads.count else { return false }
    }
    return true
  }

  /// Widen the recovery in progress. Every stage starts again for the
  /// wider scope; executions already failed are not failed again because
  /// their failure generation matches, and clients already told the
  /// narrower truth are owed the wider one. Containment failure is the
  /// only honest reason to call this.
  @discardableResult
  public mutating func escalate(
    to wider: KMetalRecoveryScope,
    contextIndex: Int = -1,
    engineIndex: Int = -1,
    reconstructible: Bool
  ) -> Bool {
    guard canEscalate(to: wider, contextIndex: contextIndex, engineIndex: engineIndex)
    else { return false }
    scope = wider
    stage = .quarantine
    completedStages = 0
    targetContext = wider == .context ? Int32(contextIndex) : -1
    targetEngine = wider == .device ? -1 : Int32(engineIndex)
    self.reconstructible = self.reconstructible && reconstructible
    generation &+= 1
    pendingFailures = 0
    indicationReconciled = false
    return true
  }

  /// The device departed. Whatever recovery was or was not running becomes
  /// a device-scope loss; the drains still run and every client is told,
  /// but no rebind ever follows.
  public mutating func removeDevice() {
    guard state != .lost else { return }
    removed = true
    state = .recovering
    scope = .device
    stage = .quarantine
    completedStages = 0
    targetContext = -1
    targetEngine = -1
    reconstructible = false
    generation &+= 1
    pendingFailures = 0
    indicationReconciled = false
  }

  /// The indication clients of this recovery generation must receive.
  public var indication: KMetalEpochIndication {
    if removed { return .deviceLost }
    return reconstructible || scope == .context ? .reset : .deviceLost
  }

  private mutating func walkChain(
    head: Int32, isContext: Bool,
    failExecution: (UInt64, Int, Int) -> KMetalRecoveryFailureVerdict
  ) {
    var cursor = head
    while cursor >= 0 {
      let index = Int(cursor)
      let next = isContext ? slots[index].contextNext : slots[index].engineNext
      if slots[index].live, slots[index].failureGeneration != generation {
        switch failExecution(
          slots[index].ticket, Int(slots[index].contextIndex), Int(slots[index].engineIndex))
        {
        case .terminal:
          slots[index].failureGeneration = generation
        case .failed:
          slots[index].failureGeneration = generation
          if slots[index].drainGeneration == 0 {
            slots[index].drainGeneration = generation
            outstandingDrains += 1
          }
        case .pending:
          pendingFailures += 1
        }
      }
      cursor = next
    }
  }

  /// Drive the recovery one pass. The hooks are the family composition's
  /// exact evidence, each called outside any lock the caller holds:
  ///
  /// - `failExecution(ticket, contextIndex, engineIndex)` fails one live
  ///   execution exactly once — the owning engine's `drainForReset`, or a
  ///   power-loss path for a whole-device loss — and answers the exact
  ///   verdict: `.failed` when this pass performed the failure, `.terminal`
  ///   when the execution already held terminal ownership (positive
  ///   completions of before the recovery included) and `.pending` when
  ///   the family cannot yet fail it, which keeps the stage open. An
  ///   indeterminate submission is never retried in place: `.pending` is
  ///   a continuation of the drain, never a re-execution.
  /// - `drainComplete(stage)` is the family's honest completion evidence
  ///   for one drain stage, polled monotonically: once true, the stage is
  ///   never polled again for this generation. The hook is not consulted
  ///   for the quarantine, failure, indication or rebind stages, which the
  ///   composition owns.
  ///
  /// The result is the stage the pass ended on, or nil when no recovery is
  /// in progress. `.indicate` means the family must now deliver
  /// ``indication`` to every affected client through its connections and
  /// reconcile with ``reconcileIndications``; `.rebind` means every
  /// obligation of the old epoch is met — for an engine or device recovery
  /// the adapter epoch itself still has to confirm its own pending count
  /// before `KMetalAdapterEpoch.rebind` succeeds.
  @discardableResult
  public mutating func advance(
    failExecution: (UInt64, Int, Int) -> KMetalRecoveryFailureVerdict,
    drainComplete: (KMetalRecoveryStage) -> Bool
  ) -> KMetalRecoveryStage? {
    guard state == .recovering, let currentScope = scope else { return nil }

    if stage == .quarantine {
      // Quarantine is the composition's own act: admission closed when the
      // recovery began and the chains capture exactly the work admitted
      // before that point. Nothing registered afterwards belongs to the
      // affected generation because the family refuses admission into a
      // quarantined scope through the engine's ended epoch or
      // `quarantined(contextIndex:engineIndex:)`.
      completedStages |= 1 << KMetalRecoveryStage.quarantine.rawValue
      stage = .failTimelines
    }

    if stage == .failTimelines {
      // Every pass re-walks exactly the affected chains: the count is
      // rebuilt rather than accumulated, and executions already failed in
      // this generation are passed over by their generation mark. The walk
      // costs in proportion to the live work of the affected scope —
      // including work already failed but not yet retired, which is still
      // live ownership — and never scans unrelated executions or retired
      // history.
      pendingFailures = 0
      switch currentScope {
      case .context:
        walkChain(
          head: contextHeads[Int(targetContext)], isContext: true,
          failExecution: failExecution)
      case .engine:
        walkChain(
          head: engineHeads[Int(targetEngine)], isContext: false,
          failExecution: failExecution)
      case .device:
        // A device recovery affects every live execution of every
        // engine. The per-engine chains together cover all registrations
        // exactly once; engines with no live work cost their empty head.
        for engine in engineHeads.indices {
          walkChain(head: engineHeads[engine], isContext: false, failExecution: failExecution)
        }
      }
      if pendingFailures != 0 { return .failTimelines }
      completedStages |= 1 << KMetalRecoveryStage.failTimelines.rawValue
      stage = .drainGpu
    }

    // The three drains run strictly in order; a completed stage is never
    // re-polled and a later stage is never polled before its predecessor
    // completed.
    while stage.rawValue >= KMetalRecoveryStage.drainGpu.rawValue,
      stage.rawValue < KMetalRecoveryStage.indicate.rawValue
    {
      let bit = UInt8(1) << stage.rawValue
      if completedStages & bit != 0 {
        stage = KMetalRecoveryStage(rawValue: stage.rawValue + 1)!
        continue
      }
      guard drainComplete(stage) else { return stage }
      completedStages |= bit
      stage = KMetalRecoveryStage(rawValue: stage.rawValue + 1)!
    }

    if stage == .indicate {
      guard indicationReconciled else { return .indicate }
      completedStages |= 1 << KMetalRecoveryStage.indicate.rawValue
      stage = .rebind
    }

    if stage == .rebind {
      if removed {
        state = .lost
        return nil
      }
    }
    return .rebind
  }

  /// Reconcile the indication obligations of this generation. The family
  /// calls it when every affected open client context has been delivered
  /// ``indication`` exactly once — for an engine or device recovery that
  /// is when `KMetalAdapterEpoch.pendingIndications` reached zero through
  /// the context table's delivery and close paths, and for a context
  /// recovery when the one affected client was told or its reference
  /// closed. Closing clients withdraw their own obligation: a dead client
  /// cannot be told, and its drains do not hold the epoch hostage.
  public mutating func reconcileIndications() -> Bool {
    // Indication is its own stage in the section 22.10 order. Accepting
    // reconciliation while a drain is still open would let one early hook
    // call erase the ordering proof before the affected references are gone.
    guard state == .recovering, stage == .indicate else { return false }
    indicationReconciled = true
    return true
  }

  /// What the indication stage currently owes.
  public func indicationState() -> KMetalRecoveryIndication {
    guard state == .recovering else { return .quiet }
    if stage.rawValue < KMetalRecoveryStage.indicate.rawValue { return .draining(stage) }
    if stage == .indicate, !indicationReconciled { return .indicating }
    return .ready
  }

  /// Finish the recovery. For an engine or device recovery the caller must
  /// already have rebound the adapter epoch — `freshEpoch` is the epoch it
  /// bound, required here so the terminal transition cannot be taken without
  /// naming the exact replacement evidence. `KMetalAdapterEpoch` remains the
  /// authoritative record of that replacement; the coordinator does not copy
  /// capability or epoch facts into a second authority. For a context
  /// recovery `freshEpoch` is the continuing device epoch: the hardware
  /// context was replaced, the device epoch persists. Either way the
  /// rebind stage must have been reached and no execution of the drained
  /// generation may still be registered as failed-but-present: the family
  /// unregisters each retired execution, so live registrations of the old
  /// generation here are exact evidence that memory, translation or
  /// execution references leaked.
  public mutating func finish(freshEpoch: UInt64) -> Bool {
    guard state == .recovering, stage == .rebind, !removed, freshEpoch != 0
    else { return false }
    // Every execution this recovery itself failed must have been
    // unregistered by now: an outstanding drain obligation is a reference
    // the drains claimed had drained. Executions that completed positively
    // before or beside the recovery carry no such obligation — their
    // remaining lifetime is ordinary object lifetime, not the recovery's
    // quarantine — and the count is exact across escalation because a
    // revisited execution answers `.terminal`, never `.failed` twice.
    guard outstandingDrains == 0 else { return false }
    state = .quiet
    scope = nil
    stage = .quarantine
    targetContext = -1
    targetEngine = -1
    pendingFailures = 0
    indicationReconciled = false
    completedStages = 0
    return true
  }

  /// Reconcile the bookkeeping of a device removal after every drain and
  /// indication finished. This clears the per-recovery cursors so the
  /// caller can inspect or retire the remaining registrations, but it does
  /// not make removal reversible: the coordinator remains `.lost` for the
  /// dead device epoch. A replacement device is a replacement composition
  /// with fresh storage and fresh epoch facts, never this terminal owner
  /// being quietly reopened.
  public mutating func finishLoss() -> Bool {
    guard state == .lost else { return false }
    scope = nil
    stage = .quarantine
    targetContext = -1
    targetEngine = -1
    pendingFailures = 0
    indicationReconciled = false
    completedStages = 0
    return true
  }
}

/// The execution-engine half of recovery ownership.
///
/// ``KMetalRecoveryCoordinator`` can only recover work it registered before
/// that work could complete or fault, while ``KMetalExecutionEngine`` is the
/// owner that knows when a command-buffer admission succeeds. Calling the two
/// in sequence is not sufficient: once the engine has returned a ticket,
/// recovery-storage exhaustion cannot honestly refuse the client operation,
/// and dropping the ticket would make the live execution invisible to exactly
/// the recovery that must fail it. This composition passes enrollment into
/// the engine's unpublished-admission point, making execution admission and
/// recovery registration one serialized outcome. A refused enrollment rolls
/// back the unpublished engine admission exactly; it publishes neither a
/// successful submission nor a synthetic reset failure.
public enum KMetalExecutionRecoveryComposition {
  /// Submit one command buffer with recovery registration as part of the
  /// same admission. `contextIndex` and `engineIndex` are the family-local
  /// recovery indices of the execution's owning context and this engine.
  /// Admission is refused before work when that scope is already quarantined,
  /// and the final enrollment check repeats the query so a scope that became
  /// quarantined during validation cannot enter the executor. Timeline object
  /// pinning is exactly the executor's full admission contract.
  public static func submit(
    engine: inout KMetalExecutionEngine,
    coordinator: inout KMetalRecoveryCoordinator,
    contextIndex: Int,
    engineIndex: Int,
    queue: KMetalCommandQueue,
    serial: UInt64,
    buffer: inout KMetalCommandBuffer,
    timelineOperations operations: UnsafeBufferPointer<KMetalTimelineOperation>,
    schedule: KMetalExecutionSchedule?,
    context: borrowing KMetalContext,
    queues: inout KMetalCommandQueueTable,
    realtimeAuthority: Bool,
    admitTimeline: (KMetalTimelinePoint, KMetalExecutionTimelineUse, KMetalCommandQueueDescription) -> Bool,
    validateCommand: (KMetalRecordedCommand, KMetalCommandQueueDescription) -> Bool,
    beginTimelineUse: (UInt64) -> Bool,
    endTimelineUse: (UInt64) -> Void
  ) -> UInt64? {
    guard !coordinator.quarantined(contextIndex: contextIndex, engineIndex: engineIndex)
    else { return nil }
    return engine.submit(
      queue: queue, serial: serial, buffer: &buffer, timelineOperations: operations,
      schedule: schedule, context: context, queues: &queues,
      realtimeAuthority: realtimeAuthority, admitTimeline: admitTimeline,
      validateCommand: validateCommand,
      beginTimelineUse: beginTimelineUse, endTimelineUse: endTimelineUse,
      enrollExecution: { ticket in
        guard !coordinator.quarantined(contextIndex: contextIndex, engineIndex: engineIndex)
        else { return false }
        return coordinator.enrollExecution(
          ticket: ticket, contextIndex: contextIndex, engineIndex: engineIndex)
      })
  }

  /// Submit one command buffer whose timeline identities are kept alive
  /// outside the executor. This is the unpinned form of ``submit`` and has
  /// the same atomic recovery-registration rule; shared-event objects must
  /// use the pinned overload.
  public static func submit(
    engine: inout KMetalExecutionEngine,
    coordinator: inout KMetalRecoveryCoordinator,
    contextIndex: Int,
    engineIndex: Int,
    queue: KMetalCommandQueue,
    serial: UInt64,
    buffer: inout KMetalCommandBuffer,
    timelineOperations operations: UnsafeBufferPointer<KMetalTimelineOperation>,
    schedule: KMetalExecutionSchedule?,
    context: borrowing KMetalContext,
    queues: inout KMetalCommandQueueTable,
    realtimeAuthority: Bool,
    admitTimeline: (KMetalTimelinePoint, KMetalExecutionTimelineUse, KMetalCommandQueueDescription) -> Bool,
    validateCommand: (KMetalRecordedCommand, KMetalCommandQueueDescription) -> Bool
  ) -> UInt64? {
    submit(
      engine: &engine, coordinator: &coordinator,
      contextIndex: contextIndex, engineIndex: engineIndex,
      queue: queue, serial: serial, buffer: &buffer, timelineOperations: operations,
      schedule: schedule, context: context, queues: &queues,
      realtimeAuthority: realtimeAuthority, admitTimeline: admitTimeline,
      validateCommand: validateCommand,
      beginTimelineUse: { _ in true }, endTimelineUse: { _ in })
  }

  /// The exact failure verdict of one registered execution behind the real
  /// execution engine. Work that is already drained, retired or unknown is
  /// terminal ownership rather than recovery work. Formed, waiting and
  /// executing work is failed through the engine's exactly-once reset drain;
  /// a refusal remains pending for a later recovery pass. The family supplies
  /// the signal and event publication edges it would supply to the engine
  /// directly.
  public static func failureVerdict(
    engine: inout KMetalExecutionEngine,
    queues: inout KMetalCommandQueueTable,
    ticket: UInt64,
    deliverSignal: (KMetalTimelinePoint, KMetalExecutionOutcome) -> Void,
    publishEvent: (KMetalExecutionEvent) -> Void
  ) -> KMetalRecoveryFailureVerdict {
    guard let state = engine.state(of: ticket) else { return .terminal }
    switch state.phase {
    case .drained:
      return .terminal
    case .formed, .waiting, .executing:
      return engine.drainForReset(
        ticket: ticket, queues: &queues,
        deliverSignal: deliverSignal, publishEvent: publishEvent) ? .failed : .pending
    }
  }

  /// Retire one execution from engine and recovery ownership as one exact
  /// pair. The coordinator registration itself is deliberately not part of
  /// `referencesDrained`: that proof covers software publication references,
  /// completion-ring references, tracing and diagnostic references. Engine
  /// retirement runs first only after registration presence was proved on
  /// this serialized composition; its success makes recovery unregistration
  /// exact because a generation-tagged ticket cannot name another live
  /// registration before generation exhaustion.
  @discardableResult
  public static func retire(
    engine: inout KMetalExecutionEngine,
    coordinator: inout KMetalRecoveryCoordinator,
    ticket: UInt64,
    referencesDrained: () -> Bool,
    endTimelineUse: (UInt64) -> Void
  ) -> Bool {
    guard coordinator.containsExecution(ticket: ticket),
      engine.retire(
        ticket, referencesDrained: referencesDrained, endTimelineUse: endTimelineUse)
    else { return false }
    return coordinator.retireExecution(ticket: ticket)
  }

  /// The unpinned-timeline form of ``retire``.
  @discardableResult
  public static func retire(
    engine: inout KMetalExecutionEngine,
    coordinator: inout KMetalRecoveryCoordinator,
    ticket: UInt64,
    referencesDrained: () -> Bool
  ) -> Bool {
    retire(
      engine: &engine, coordinator: &coordinator, ticket: ticket,
      referencesDrained: referencesDrained, endTimelineUse: { _ in })
  }
}

/// The context-table half of hardware-context recovery.
///
/// A recovery isolated to one hardware context is deliberately not an
/// adapter-epoch recovery: unaffected contexts continue in the live device
/// epoch, while the affected context must stop admitting work immediately,
/// receive its explicit indication, drain its references and be replaced by
/// a fresh driver context. This enum is the narrow serialized composition
/// that makes those facts one decision rather than relying on every family
/// admission path to remember to consult ``KMetalRecoveryCoordinator``.
///
/// The coordinator remains the authority for the recovery stages. The table
/// remains the authority for context identity, resolution and close
/// lifetime. `begin` first proves both halves can accept the same decision,
/// then quarantines exactly that slot: subsequent `resolve`, `description`
/// and `beginUse` calls fail for the affected context even though the
/// adapter epoch itself remains live. Context replacement is always a reset
/// indication, never device loss; if isolation widens to an engine or the
/// device, ``escalate`` ends the adapter epoch in the same serialized pass
/// so every open client receives the wider truth through the adapter
/// composition.
public enum KMetalContextRecoveryComposition {
  /// Begin recovery of exactly `context`. `engineIndex` names the engine on
  /// which the faulting hardware context was isolated. The report must name
  /// the same adapter and local context identity: recovery never uses the
  /// privacy-preserving report as a hint and then guesses which context it
  /// meant. The report's honest scope must permit context isolation; a
  /// family that knows only an engine or device boundary must begin the
  /// wider adapter recovery instead of pretending this context was isolated.
  ///
  /// The adapter must be live and the context must be a live unrecovered
  /// member of its current epoch. No entitlement or operation mask is part
  /// of this decision: recovery is removal of a faulted hardware context,
  /// never work admission, and losing authority cannot be allowed to keep
  /// the old context executable.
  @discardableResult
  public static func begin(
    coordinator: inout KMetalRecoveryCoordinator,
    contexts: inout KMetalContextTable,
    adapter: borrowing KMetalAdapterEpoch,
    context: KMetalDriverContext,
    report: KMetalFaultReport,
    engineIndex: Int,
    reconstructible: Bool
  ) -> Bool {
    guard adapter.state == .live, report.adapter == adapter.adapter,
      report.context == context.raw,
      let contextIndex = contexts.liveRecoveryIndex(context, adapter: adapter),
      coordinator.canBegin(
        scope: .context, report: report,
        contextIndex: contextIndex, engineIndex: engineIndex)
    else { return false }
    // `begin` performs no fallible work after the same `canBegin` predicate
    // above on this serialized owner. Quarantine the table after it so a
    // refused coordinator transition never stops a healthy context.
    guard coordinator.begin(
      scope: .context, report: report,
      contextIndex: contextIndex, engineIndex: engineIndex,
      reconstructible: reconstructible)
    else { return false }
    contexts.beginRecovery(at: contextIndex)
    return true
  }

  /// Deliver the affected client's context-recovery indication exactly
  /// once, and only when the coordinator has reached the indication stage:
  /// the notification is part of the ordered recovery, never evidence that
  /// can run ahead of failure and drain. The returned indication is what the
  /// driver sends over the client connection; a second call, a closed
  /// reference and a context outside the recovery all produce nil. Delivery
  /// is recorded in the table so reconciliation cannot depend on the
  /// family's say-so alone.
  public static func indicate(
    coordinator: borrowing KMetalRecoveryCoordinator,
    contexts: inout KMetalContextTable,
    context: KMetalDriverContext
  ) -> KMetalEpochIndication? {
    guard coordinator.scope == .context,
      coordinator.indicationState() == .indicating
    else { return nil }
    return contexts.indicateRecovery(context)
  }

  /// Reconcile the indication stage for a context recovery. The obligation
  /// is settled either by exact delivery through ``indicate`` or by the
  /// client reference closing first. Passing another live context is not
  /// evidence: only the recovery-stopped context can settle this stage.
  @discardableResult
  public static func reconcileIndications(
    coordinator: inout KMetalRecoveryCoordinator,
    contexts: borrowing KMetalContextTable,
    context: KMetalDriverContext
  ) -> Bool {
    guard coordinator.scope == .context,
      coordinator.indicationState() == .indicating,
      contexts.recoveryIndicationSettled(context)
    else { return false }
    return coordinator.reconcileIndications()
  }

  /// Widen a context recovery that containment could not hold. The device
  /// epoch was live until this point, so this composition must close it now;
  /// otherwise unaffected clients could continue submitting old-epoch work
  /// while the wider recovery drains underneath them. The adapter indication
  /// is reset only with positive exact reconstruction evidence and loss
  /// otherwise. Every open context, including one already told the narrower
  /// context reset, becomes owed this wider indication generation.
  @discardableResult
  public static func escalate(
    coordinator: inout KMetalRecoveryCoordinator,
    adapter: inout KMetalAdapterEpoch,
    to wider: KMetalRecoveryScope,
    engineIndex: Int = -1,
    reconstructible: Bool
  ) -> Bool {
    guard coordinator.scope == .context, wider == .engine || wider == .device,
      adapter.state == .live,
      coordinator.canEscalate(to: wider, engineIndex: engineIndex)
    else { return false }
    let indication: KMetalEpochIndication = reconstructible ? .reset : .deviceLost
    // Both transitions were fully prevalidated on this serialized owner.
    // Closing admission happens before publishing the wider recovery stage,
    // so no old-epoch work can enter through the still-live adapter.
    guard adapter.endEpoch(indication) else { return false }
    return coordinator.escalate(
      to: wider, engineIndex: engineIndex, reconstructible: reconstructible)
  }

  /// Finish a hardware-context recovery after its rebind stage. The device
  /// epoch is required to be the same live epoch throughout; `finish` passes
  /// it as the coordinator's replacement evidence because context recovery
  /// replaces the hardware context, never the adapter/device epoch. The old
  /// driver context remains permanently non-admitting and closes through the
  /// ordinary drain-gated reference lifetime. Its replacement is a fresh
  /// `KMetalContextTable.create` after this point.
  @discardableResult
  public static func finish(
    coordinator: inout KMetalRecoveryCoordinator,
    adapter: borrowing KMetalAdapterEpoch
  ) -> Bool {
    guard coordinator.scope == .context, coordinator.currentStage == .rebind,
      coordinator.outstandingDrains == 0, adapter.state == .live
    else { return false }
    return coordinator.finish(freshEpoch: adapter.epoch)
  }
}

/// The adapter-epoch half of engine and whole-device recovery.
///
/// `KMetalRecoveryCoordinator` deliberately cannot end or rebind a
/// ``KMetalAdapterEpoch`` by itself: the epoch owner and the execution
/// recovery owner are separate serialized objects in a driver service.
/// These operations are the narrow composition that keeps their ordering
/// honest. Ending the epoch is validated before the one-way transition,
/// indications reconcile only when the epoch owner says every enrolled
/// client obligation is gone, and rebind happens only after the recovery
/// reached its rebind stage with no recovery-failed execution drain still
/// outstanding. Context recovery is excluded deliberately: replacing one
/// hardware context does not end the device epoch.
public enum KMetalAdapterRecoveryComposition {
  /// Begin an engine or device recovery and close admission into the
  /// adapter epoch as one serialized decision. The report must name this
  /// adapter; a fault of another adapter is never recovery evidence here.
  /// false performs neither
  /// transition. The indication is reset only with positive exact
  /// reconstruction evidence; otherwise clients are told the truth that
  /// their device state is lost.
  @discardableResult
  public static func begin(
    coordinator: inout KMetalRecoveryCoordinator,
    adapter: inout KMetalAdapterEpoch,
    scope: KMetalRecoveryScope,
    report: KMetalFaultReport,
    engineIndex: Int = -1,
    reconstructible: Bool
  ) -> Bool {
    guard scope == .engine || scope == .device,
      adapter.state == .live, report.adapter == adapter.adapter,
      coordinator.canBegin(
        scope: scope, report: report, engineIndex: engineIndex)
    else { return false }
    let indication: KMetalEpochIndication = reconstructible ? .reset : .deviceLost
    // Both transition preconditions were checked above on this serialized
    // composition. The order is still significant: clients lose admission
    // before the recovery can publish failure/rebind evidence, so no new
    // old-epoch work can slip between the two owners.
    guard adapter.endEpoch(indication) else { return false }
    return coordinator.begin(
      scope: scope, report: report, engineIndex: engineIndex,
      reconstructible: reconstructible)
  }

  /// Widen an engine or device recovery while keeping the client-visible
  /// indication truthful. Widening the scope alone never softens a loss:
  /// when reconstruction evidence is absent the epoch owner must advance
  /// reset to loss as a new indication generation, so a client already told
  /// "reset" is told the wider truth exactly once more. If the epoch is
  /// already indicating loss, no second loss indication generation is made.
  @discardableResult
  public static func escalate(
    coordinator: inout KMetalRecoveryCoordinator,
    adapter: inout KMetalAdapterEpoch,
    to wider: KMetalRecoveryScope,
    engineIndex: Int = -1,
    reconstructible: Bool
  ) -> Bool {
    guard wider == .engine || wider == .device,
      coordinator.scope == .engine || coordinator.scope == .device,
      adapter.state == .ending,
      coordinator.canEscalate(to: wider, engineIndex: engineIndex)
    else { return false }
    if !reconstructible {
      switch adapter.currentIndication {
      case .reset?:
        guard adapter.escalateToDeviceLoss() else { return false }
      case .deviceLost?:
        break
      case nil:
        return false
      }
    }
    return coordinator.escalate(
      to: wider, engineIndex: engineIndex, reconstructible: reconstructible)
  }

  /// Remove the device from both owners. Removal is terminal in each:
  /// drains and indications still run, but neither owner can rebind this
  /// epoch afterwards.
  public static func removeDevice(
    coordinator: inout KMetalRecoveryCoordinator,
    adapter: inout KMetalAdapterEpoch
  ) {
    adapter.remove()
    coordinator.removeDevice()
  }

  /// Deliver the current adapter-epoch indication to one open client. The
  /// coordinator must already have reached the indication stage, so the
  /// notification cannot overtake exact failure and drain evidence. The
  /// returned indication is what the driver sends on that client's
  /// connection; exact-once accounting remains in the context table and
  /// adapter epoch owner.
  public static func indicate(
    coordinator: borrowing KMetalRecoveryCoordinator,
    contexts: inout KMetalContextTable,
    adapter: inout KMetalAdapterEpoch,
    context: KMetalDriverContext
  ) -> KMetalEpochIndication? {
    guard coordinator.scope == .engine || coordinator.scope == .device,
      coordinator.indicationState() == .indicating
    else { return nil }
    return contexts.indicate(context, adapter: &adapter)
  }

  /// Reconcile indication delivery only after the adapter epoch owner
  /// accounts for every enrolled client. Closing a client withdraws that
  /// client's obligation in the epoch owner, so a dead client cannot hold
  /// recovery open, but no open client may be skipped.
  @discardableResult
  public static func reconcileIndications(
    coordinator: inout KMetalRecoveryCoordinator,
    adapter: borrowing KMetalAdapterEpoch
  ) -> Bool {
    guard adapter.pendingIndications == 0,
      coordinator.indicationState() == .indicating
    else { return false }
    return coordinator.reconcileIndications()
  }

  /// Rebind the adapter epoch and close the recovery bookkeeping in the
  /// specification's order. The replacement facts must name the same
  /// adapter and device with a strictly later epoch. false performs no
  /// rebind and does not close the recovery. The adapter transition is
  /// made only when every recovery drain and indication obligation has
  /// already reached the coordinator's rebind stage.
  @discardableResult
  public static func finish(
    coordinator: inout KMetalRecoveryCoordinator,
    adapter: inout KMetalAdapterEpoch,
    replacement: KMetalAdapterEpochFacts
  ) -> Bool {
    guard coordinator.scope == .engine || coordinator.scope == .device,
      coordinator.currentStage == .rebind,
      coordinator.outstandingDrains == 0,
      adapter.state == .ending,
      adapter.pendingIndications == 0,
      !replacement.replacing,
      replacement.adapter == adapter.facts.adapter,
      replacement.device == adapter.facts.device,
      replacement.epoch > adapter.facts.epoch
    else { return false }
    guard adapter.rebind(to: replacement) else { return false }
    return coordinator.finish(freshEpoch: replacement.epoch)
  }
}
