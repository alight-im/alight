import Synchronization

/// The identity of one open process-energy account in a scheduler-native run
/// book. The token is kernel-private evidence: an object owner resolves the
/// donating scheduling subject to this exact account before the dispatch
/// machine ever charges it.
public struct SchedulerEnergyAccount: Equatable, Sendable {
  public let book: UInt64
  public let generation: UInt64
  public let slot: Int

  @_semantics("tarwin.context.any")
  public init(book: UInt64, generation: UInt64, slot: Int) {
    self.book = book
    self.generation = generation
    self.slot = slot
  }
}

/// CPU-energy evidence drained from one account cell since the previous
/// drain. Energy is split into whole microjoules and a femtojoule remainder
/// so the owner can preserve exact fractions across samples; unmodelled run
/// time remains time rather than being charged at an invented rate.
public struct SchedulerEnergyAccountDelta: Equatable, Sendable {
  public let runtimeNs: UInt64
  public let unmodelledNs: UInt64
  public let microjoules: UInt64
  public let femtojoules: UInt64

  @_semantics("tarwin.context.any")
  public init(
    runtimeNs: UInt64, unmodelledNs: UInt64, microjoules: UInt64, femtojoules: UInt64
  ) {
    self.runtimeNs = runtimeNs
    self.unmodelledNs = unmodelledNs
    self.microjoules = microjoules
    self.femtojoules = femtojoules
  }
}

/// Projection of the process-energy intervals still open on CPUs at one
/// serialized sampling instant. `exact` is read-only evidence: it is not
/// committed to the account, so a later boundary charges the whole interval
/// once and a later projection starts from that boundary rather than
/// double-counting the earlier sample. `unavailable` means the inverse CPU
/// list or a boundary cursor contradicted the account, so no partial
/// projection may be published as if it were complete.
public enum SchedulerEnergyOpenProjection: Equatable, Sendable {
  case exact(SchedulerEnergyAccountDelta)
  case unavailable
}

/// Run time per frequency on the dispatch path (Tarwin §26.5), without a
/// lock shared between CPUs.
///
/// Each CPU owns one slot and is the only writer of that slot's boundary,
/// binding and rate words. Energy owed to a process is added to that
/// account's atomic cell, so a switch touches only its own CPU slot and the
/// cells of the outgoing and incoming accounts. A serialized object owner may
/// drain cells for reporting or teardown while CPUs continue running; the
/// atomic additions and exchanges make every accepted interval belong to
/// exactly one sample.
///
/// A CPU adds the interval it is in at its next boundary: a dispatch switch,
/// an exact accepted frequency boundary, or `settle` at a scheduler tick.
/// Committed sampling may lack at most the still-open interval since each
/// CPU's last boundary, while the serialized projection API reads that open
/// interval exactly without committing it. Time before the first boundary
/// and time with no bound account is machine time, never process energy.
///
/// Storage is fixed and caller-pinned. There is no allocation, resize or
/// sleeping retry in the dispatch path; malformed identity, reversed time,
/// an impossible CPU or a closed generation refuses the boundary instead of
/// manufacturing charge.
@safe
public struct SchedulerEnergyRunBook: @unchecked Sendable {
  private static var wordsPerSlot: Int { 8 }
  private static var femtojoulesPerMicrojoule: UInt64 { 1_000_000_000 }
  private static var modelled: UInt64 { 1 << 32 }

  // Account-cell words. The inverse CPU head is a link word encoded as CPU
  // index plus one; zero is the empty list. It lets exact sampling visit only
  // CPUs actually bound to the account rather than scanning machine capacity.
  private static var generationWord: Int { 0 }
  private static var runningWord: Int { 1 }
  private static var runtimeWord: Int { 2 }
  private static var unmodelledWord: Int { 3 }
  private static var microjouleWord: Int { 4 }
  private static var femtojouleWord: Int { 5 }
  private static var cpuHeadWord: Int { 6 }

  // CPU-slot words. The previous/next words form the owning account's
  // intrusive inverse list. They are mutated only at owning-CPU boundaries
  // under the scheduler serialization documented on `switchCPU`; readers of
  // the projection API provide that same serialization.
  private static var boundWord: Int { 0 }
  private static var boundGenerationWord: Int { 1 }
  private static var lastWord: Int { 2 }
  private static var rateWord: Int { 3 }
  private static var previousForAccountWord: Int { 4 }
  private static var nextForAccountWord: Int { 5 }

  /// Bytes required for the account cells followed by the per-CPU slots.
  /// Every slot is eight 64-bit words (one cache line), so two CPUs share a
  /// line only when they charge the same process account.
  @_semantics("tarwin.context.any")
  public static func byteCount(accountCount: Int, cpuCount: Int) -> Int? {
    guard accountCount > 0, cpuCount > 0 else { return nil }
    let (slots, first) = accountCount.addingReportingOverflow(cpuCount)
    let (bytes, second) = slots.multipliedReportingOverflow(by: wordsPerSlot &* 8)
    return first || second ? nil : bytes
  }

  /// Identity of the object owner's account namespace. Zero is refused so a
  /// default token can never be live.
  public let id: UInt64
  public let accountCount: Int
  public let cpuCount: Int
  private let cells: UnsafeMutablePointer<Atomic<UInt64>>
  private let cpus: UnsafeMutablePointer<Atomic<UInt64>>

  /// Lay the run book over aligned caller-pinned memory. The memory
  /// must remain pinned and exclusively owned by this book until machine
  /// shutdown. It is initialized here; bytes beyond the required prefix are
  /// not used.
  // Invariant: The caller keeps `memory` valid, pinned and exclusive for the
  // lifetime of every copied handle. Count and alignment are checked before
  // binding, and the CPU/cell split is derived from the same checked counts.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    id: UInt64, memory: UnsafeMutableRawBufferPointer, accountCount: Int, cpuCount: Int
  ) {
    guard id != 0,
      let bytes = Self.byteCount(accountCount: accountCount, cpuCount: cpuCount),
      let base = memory.baseAddress, memory.count >= bytes,
      UInt(bitPattern: base) & 63 == 0,
      MemoryLayout<Atomic<UInt64>>.stride == 8
    else { return nil }
    let words = bytes / 8
    let all = unsafe base.bindMemory(to: Atomic<UInt64>.self, capacity: words)
    for index in 0..<words { unsafe all.advanced(by: index).initialize(to: Atomic(0)) }
    self.id = id
    self.accountCount = accountCount
    self.cpuCount = cpuCount
    unsafe cells = unsafe all
    unsafe cpus = unsafe all.advanced(by: accountCount &* Self.wordsPerSlot)
  }

  // Invariant: `slot` is range-checked by every public entry point before
  // this fixed-width cell address is formed.
  @_semantics("tarwin.context.any")
  private func cell(_ slot: Int) -> UnsafeMutablePointer<Atomic<UInt64>> {
    unsafe cells.advanced(by: slot &* Self.wordsPerSlot)
  }

  // Invariant: `cpu` is range-checked by every public entry point before
  // this fixed-width CPU-slot address is formed.
  @_semantics("tarwin.context.any")
  private func slot(_ cpu: Int) -> UnsafeMutablePointer<Atomic<UInt64>> {
    unsafe cpus.advanced(by: cpu &* Self.wordsPerSlot)
  }

  /// Open one account cell for a generation chosen by the serialized object
  /// owner. The owner must choose a nonzero generation that cannot alias a
  /// still-running older generation of the same slot. Nil means the slot or
  /// generation is malformed or the prior generation was not retired and
  /// drained exactly; opening over undrained evidence would silently destroy
  /// process energy. The returned token is the only identity the dispatch
  /// path may charge.
  // Invariant: `slot` is checked before the cell store.
  @_semantics("tarwin.context.any")
  public func openAccount(slot: Int, generation: UInt64) -> SchedulerEnergyAccount? {
    guard generation != 0, slot >= 0, slot < accountCount else { return nil }
    let target = unsafe cell(slot)
    guard unsafe target[Self.generationWord].load(ordering: .sequentiallyConsistent) == 0,
      unsafe target[Self.runningWord].load(ordering: .sequentiallyConsistent) == 0,
      unsafe target[Self.runtimeWord].load(ordering: .relaxed) == 0,
      unsafe target[Self.unmodelledWord].load(ordering: .relaxed) == 0,
      unsafe target[Self.microjouleWord].load(ordering: .relaxed) == 0,
      unsafe target[Self.femtojouleWord].load(ordering: .relaxed) == 0,
      unsafe target[Self.cpuHeadWord].load(ordering: .relaxed) == 0
    else { return nil }
    unsafe target[Self.generationWord].store(generation, ordering: .sequentiallyConsistent)
    return SchedulerEnergyAccount(book: id, generation: generation, slot: slot)
  }

  /// Close an account cell to additional dispatch runs. False while any CPU
  /// still owns a run bound to it; the object owner retries after those runs
  /// end. A CPU that observes the zeroed generation while trying to bind
  /// refuses that run rather than reviving the account.
  // Invariant: `slot` is checked before the generation exchange and restore.
  @_semantics("tarwin.context.any")
  public func retireAccount(slot: Int) -> Bool {
    guard slot >= 0, slot < accountCount else { return false }
    let target = unsafe cell(slot)
    let generation = unsafe target[Self.generationWord].exchange(
      0, ordering: .sequentiallyConsistent)
    guard unsafe target[Self.runningWord].load(ordering: .sequentiallyConsistent) == 0 else {
      unsafe target[Self.generationWord].store(generation, ordering: .sequentiallyConsistent)
      return false
    }
    return true
  }

  /// Number of CPUs currently bound to one account. This is object-owner
  /// evidence used to know when retirement can succeed; it is not a policy
  /// decision of the dispatch machine.
  // Invariant: `slot` is checked before its cell is read.
  @_semantics("tarwin.context.any")
  public func runningCPUs(slot: Int) -> UInt64? {
    guard slot >= 0, slot < accountCount else { return nil }
    return unsafe cell(slot)[Self.runningWord].load(ordering: .sequentiallyConsistent)
  }

  /// Drain the process-energy evidence CPUs have added to one account since
  /// the previous drain. The exchange/atomic-add pairing attributes every
  /// accepted interval to exactly one drain. Evidence still inside an open
  /// CPU interval is not included until that CPU reaches a boundary.
  // Invariant: `slot` is checked before the four cell exchanges.
  @_semantics("tarwin.context.any")
  public func drainAccount(slot: Int) -> SchedulerEnergyAccountDelta? {
    guard slot >= 0, slot < accountCount else { return nil }
    let target = unsafe cell(slot)
    return SchedulerEnergyAccountDelta(
      runtimeNs: unsafe target[Self.runtimeWord].exchange(0, ordering: .relaxed),
      unmodelledNs: unsafe target[Self.unmodelledWord].exchange(0, ordering: .relaxed),
      microjoules: unsafe target[Self.microjouleWord].exchange(0, ordering: .relaxed),
      femtojoules: unsafe target[Self.femtojouleWord].exchange(0, ordering: .relaxed))
  }

  /// Whether every account cell and CPU boundary slot is still in its
  /// initialized zero state. Boot composition uses this to prove it is not
  /// attaching a book that already has unknown accounting history or a stale
  /// owning-CPU cursor.
  @_semantics("tarwin.context.any")
  public var isFresh: Bool {
    for word in 0..<(accountCount &* Self.wordsPerSlot) {
      if unsafe cells[word].load(ordering: .relaxed) != 0 { return false }
    }
    for word in 0..<(cpuCount &* Self.wordsPerSlot) {
      if unsafe cpus[word].load(ordering: .relaxed) != 0 { return false }
    }
    return true
  }

  // MARK: Inverse owning-CPU list

  // Invariant: `cpu` and `accountSlot` were range-checked by the boundary
  // operation. Link words are CPU indexes plus one so zero is nil.
  @_semantics("tarwin.context.any")
  private static func linkWord(_ cpu: Int) -> UInt64 { UInt64(cpu) &+ 1 }

  // Invariant: `word` came from this book's inverse-list storage.
  @_semantics("tarwin.context.any")
  private static func linkedCPU(_ word: UInt64) -> Int? {
    guard word != 0, word <= UInt64(Int.max) &+ 1 else { return nil }
    return Int(word &- 1)
  }

  // Invariant: as `linkWord`; the caller holds the scheduler serialization
  // that excludes every other boundary mutation of these words.
  @_semantics("tarwin.context.any")
  private func linkCPU(_ cpu: Int, to accountSlot: Int) {
    let target = unsafe cell(accountSlot)
    let own = unsafe slot(cpu)
    let cpuWord = Self.linkWord(cpu)
    let head = unsafe target[Self.cpuHeadWord].load(ordering: .relaxed)
    unsafe own[Self.previousForAccountWord].store(0, ordering: .relaxed)
    unsafe own[Self.nextForAccountWord].store(head, ordering: .relaxed)
    if let previousHead = Self.linkedCPU(head) {
      unsafe slot(previousHead)[Self.previousForAccountWord].store(cpuWord, ordering: .relaxed)
    }
    unsafe target[Self.cpuHeadWord].store(cpuWord, ordering: .relaxed)
  }

  // Invariant: as `linkCPU`; `cpu` is currently linked in `accountSlot`'s
  // list. Removal completes before the running count is decremented so the
  // retirement protocol can never succeed while list mutation is in flight.
  @_semantics("tarwin.context.any")
  private func unlinkCPU(_ cpu: Int, from accountSlot: Int) {
    let target = unsafe cell(accountSlot)
    let own = unsafe slot(cpu)
    let previous = unsafe own[Self.previousForAccountWord].load(ordering: .relaxed)
    let next = unsafe own[Self.nextForAccountWord].load(ordering: .relaxed)
    if let previousCPU = Self.linkedCPU(previous) {
      unsafe slot(previousCPU)[Self.nextForAccountWord].store(next, ordering: .relaxed)
    } else {
      unsafe target[Self.cpuHeadWord].store(next, ordering: .relaxed)
    }
    if let nextCPU = Self.linkedCPU(next) {
      unsafe slot(nextCPU)[Self.previousForAccountWord].store(previous, ordering: .relaxed)
    }
    unsafe own[Self.previousForAccountWord].store(0, ordering: .relaxed)
    unsafe own[Self.nextForAccountWord].store(0, ordering: .relaxed)
  }

  // MARK: Owning-CPU boundaries

  /// The dispatch boundary of `cpu`, called on that CPU under the scheduler's
  /// serialization: the interval since its last boundary is added to the
  /// account it ran for, and the CPU runs for `next` at `frequencyHz` from
  /// `now`. `next` must be nil exactly when `frequencyHz` is zero. A kernel
  /// thread and idle both use nil; the machine time is not process energy.
  ///
  /// `model` answers exact sustained microwatts for this CPU at a frequency
  /// or nil when that frequency is absent from certified evidence. Time at
  /// an unmodelled frequency is counted as unmodelled run time, never at an
  /// interpolated or neighboring power. False leaves every input boundary
  /// fact unchanged except for the atomic bind validation of a recycled
  /// account, which is itself fail-closed evidence.
  // Invariant: `cpu` and account slot are checked before their fixed cells
  // are addressed. The CPU slot is owned by the calling CPU; cross-CPU cells
  // are updated only atomically.
  @_semantics("tarwin.context.any")
  public func switchCPU(
    _ cpu: Int, at now: UInt64, to next: SchedulerEnergyAccount?, frequencyHz: UInt64,
    model: (Int, UInt64) -> UInt32?
  ) -> Bool {
    guard cpu >= 0, cpu < cpuCount, (next == nil) == (frequencyHz == 0) else { return false }
    let own = unsafe slot(cpu)
    let last = unsafe own[Self.lastWord].load(ordering: .relaxed)
    guard now >= last else { return false }
    let bound = unsafe own[Self.boundWord].load(ordering: .relaxed)
    let boundGeneration = unsafe own[Self.boundGenerationWord].load(ordering: .relaxed)
    var same = false
    if let next {
      guard next.book == id, next.slot >= 0, next.slot < accountCount, next.generation != 0
      else { return false }
      same = bound == UInt64(next.slot) &+ 1 && boundGeneration == next.generation
      if !same {
        // Publication pairs with retirement: the running count is visible
        // before the generation check, so either the retire observer sees a
        // running CPU or this bind sees the closed generation and backs out.
        let target = unsafe cell(next.slot)
        unsafe target[Self.runningWord].add(1, ordering: .sequentiallyConsistent)
        guard unsafe target[Self.generationWord].load(ordering: .sequentiallyConsistent)
          == next.generation
        else {
          unsafe target[Self.runningWord].subtract(1, ordering: .sequentiallyConsistent)
          return false
        }
      }
    }
    unsafe charge(own, to: now)
    if !same {
      if bound != 0 {
        unlinkCPU(cpu, from: Int(bound &- 1))
        unsafe cell(Int(bound &- 1))[Self.runningWord].subtract(
          1, ordering: .sequentiallyConsistent)
      }
      // A CPU slot has one previous/next pair. The old inverse-list link is
      // therefore removed before the new one is installed; publishing the new
      // running count first is what keeps retirement fail-closed across the
      // ordered transition.
      if let next {
        linkCPU(cpu, to: next.slot)
        unsafe own[Self.boundWord].store(UInt64(next.slot) &+ 1, ordering: .relaxed)
        unsafe own[Self.boundGenerationWord].store(next.generation, ordering: .relaxed)
      } else {
        unsafe own[Self.boundWord].store(0, ordering: .relaxed)
        unsafe own[Self.boundGenerationWord].store(0, ordering: .relaxed)
      }
    }
    unsafe own[Self.rateWord].store(rate(cpu, frequencyHz, model), ordering: .relaxed)
    return true
  }

  /// Close the current interval at `now` because `cpu` crossed a frequency
  /// boundary while continuing to run the same account. Idle time has no
  /// process rate to update and only moves the CPU boundary. A nonzero
  /// frequency is mandatory while an account is bound.
  // Invariant: as `switchCPU`; only the owning CPU's slot is written.
  @_semantics("tarwin.context.any")
  public func frequencyChanged(
    cpu: Int, at now: UInt64, frequencyHz: UInt64, model: (Int, UInt64) -> UInt32?
  ) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let own = unsafe slot(cpu)
    let last = unsafe own[Self.lastWord].load(ordering: .relaxed)
    guard now >= last else { return false }
    let running = unsafe own[Self.boundWord].load(ordering: .relaxed) != 0
    guard !running || frequencyHz != 0 else { return false }
    unsafe charge(own, to: now)
    if running {
      unsafe own[Self.rateWord].store(rate(cpu, frequencyHz, model), ordering: .relaxed)
    }
    return true
  }

  /// Close and immediately reopen the current interval at `now` without
  /// changing its account or frequency. This makes scheduler-tick energy
  /// visible without waiting for the next dispatch or frequency transition.
  // Invariant: as `switchCPU`; only the owning CPU's slot is written.
  @_semantics("tarwin.context.any")
  public func settle(cpu: Int, at now: UInt64) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let own = unsafe slot(cpu)
    let last = unsafe own[Self.lastWord].load(ordering: .relaxed)
    guard now >= last else { return false }
    unsafe charge(own, to: now)
    return true
  }

  /// The account slot `cpu` most recently bound, or nil for idle/kernel
  /// time and for an out-of-range CPU. This is evidence for diagnostics and
  /// composition tests; object identity remains the generationed account.
  // Invariant: `cpu` is checked before its slot is read.
  @_semantics("tarwin.context.any")
  public func boundAccountSlot(cpu: Int) -> Int? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let bound = unsafe slot(cpu)[Self.boundWord].load(ordering: .relaxed)
    return bound == 0 ? nil : Int(bound &- 1)
  }

  /// Project the still-open CPU intervals of one live account at `now`
  /// without committing them. This is the battery-usage sampling edge: a
  /// page can be settled to one instant instead of omitting every interval
  /// that has not yet reached a dispatch, frequency or explicit settlement
  /// boundary.
  ///
  /// The caller must provide the same machine-wide scheduler serialization
  /// as the boundary operations. That is what makes the multiword inverse
  /// CPU list and boundary cursors coherent; the method itself takes no lock
  /// and performs no allocation. Its cost is proportional to CPUs currently
  /// bound to this account, never machine CPU count or process-table capacity.
  /// A reversed cursor, stale generation, malformed inverse link or count
  /// contradiction is `.unavailable` evidence rather than a partial row.
  // Invariant: account identity and every link/index are range-checked
  // before fixed storage is addressed. CPU-boundary words are only read here;
  // the caller's serialization supplies the coherence invariant above.
  @_semantics("tarwin.context.any")
  public func projectOpenIntervals(
    _ account: SchedulerEnergyAccount, at now: UInt64
  ) -> SchedulerEnergyOpenProjection? {
    guard account.book == id, account.generation != 0,
      account.slot >= 0, account.slot < accountCount
    else { return nil }
    let target = unsafe cell(account.slot)
    guard unsafe target[Self.generationWord].load(ordering: .sequentiallyConsistent)
      == account.generation
    else { return nil }
    let expectedRunning = unsafe target[Self.runningWord].load(ordering: .sequentiallyConsistent)
    var link = unsafe target[Self.cpuHeadWord].load(ordering: .relaxed)
    var seen = 0
    var runtimeNs: UInt64 = 0
    var unmodelledNs: UInt64 = 0
    var microjoules: UInt64 = 0
    var femtojoules: UInt64 = 0
    while link != 0 {
      guard seen < cpuCount, let cpu = Self.linkedCPU(link), cpu < cpuCount
      else { return .unavailable }
      let own = unsafe slot(cpu)
      guard unsafe own[Self.boundWord].load(ordering: .relaxed) == UInt64(account.slot) &+ 1,
        unsafe own[Self.boundGenerationWord].load(ordering: .relaxed) == account.generation
      else { return .unavailable }
      let last = unsafe own[Self.lastWord].load(ordering: .relaxed)
      guard last <= now else { return .unavailable }
      let nanoseconds = now &- last
      if nanoseconds != 0 {
        runtimeNs = Self.saturatingSum(runtimeNs, nanoseconds)
        let rate = unsafe own[Self.rateWord].load(ordering: .relaxed)
        if rate & Self.modelled == 0 {
          unmodelledNs = Self.saturatingSum(unmodelledNs, nanoseconds)
        } else {
          let power = rate & 0xffff_ffff
          if power != 0 {
            let energy = Self.splitEnergy(nanoseconds: nanoseconds, powerMicrowatts: power)
            microjoules = Self.saturatingSum(microjoules, energy.microjoules)
            let (sum, overflow) = femtojoules.addingReportingOverflow(energy.femtojoules)
            if overflow {
              microjoules = .max
              femtojoules = 0
            } else {
              femtojoules = sum
              microjoules = Self.saturatingSum(
                microjoules, femtojoules / Self.femtojoulesPerMicrojoule)
              femtojoules %= Self.femtojoulesPerMicrojoule
            }
          }
        }
      }
      seen += 1
      link = unsafe own[Self.nextForAccountWord].load(ordering: .relaxed)
    }
    guard UInt64(seen) == expectedRunning else { return .unavailable }
    return .exact(SchedulerEnergyAccountDelta(
      runtimeNs: runtimeNs, unmodelledNs: unmodelledNs,
      microjoules: microjoules, femtojoules: femtojoules))
  }

  @_semantics("tarwin.context.any")
  private func rate(_ cpu: Int, _ frequencyHz: UInt64, _ model: (Int, UInt64) -> UInt32?)
    -> UInt64
  {
    guard frequencyHz != 0, let power = model(cpu, frequencyHz) else { return 0 }
    return Self.modelled | UInt64(power)
  }

  // Invariant: `powerMicrowatts` is a certified 32-bit sustained-power row;
  // `nanoseconds / 1e9` times it may exceed UInt64, in which case the public
  // saturating counter receives the largest representable whole-microjoule
  // evidence rather than wrapping.
  @_semantics("tarwin.context.any")
  private static func splitEnergy(nanoseconds: UInt64, powerMicrowatts: UInt64) -> (
    microjoules: UInt64, femtojoules: UInt64
  ) {
    let unit = femtojoulesPerMicrojoule
    let (whole, overflow) = (nanoseconds / unit).multipliedReportingOverflow(
      by: powerMicrowatts)
    let part = (nanoseconds % unit) &* powerMicrowatts
    let (microjoules, second) = whole.addingReportingOverflow(part / unit)
    return overflow || second ? (.max, part % unit) : (microjoules, part % unit)
  }

  // Invariant: saturating addition is explicit evidence at the public UInt64
  // boundary; no cumulative energy or runtime may wrap into a smaller report.
  @_semantics("tarwin.context.any")
  private static func saturatingSum(_ left: UInt64, _ right: UInt64) -> UInt64 {
    let (sum, overflow) = left.addingReportingOverflow(right)
    return overflow ? .max : sum
  }

  // Invariant: `own` is the validated slot of the calling CPU. `last <= now`
  // was checked by the public boundary. `bound`, when nonzero, encodes an
  // account slot plus one previously validated by this same book.
  @_semantics("tarwin.context.any")
  private func charge(_ own: UnsafeMutablePointer<Atomic<UInt64>>, to now: UInt64) {
    let last = unsafe own[Self.lastWord].load(ordering: .relaxed)
    unsafe own[Self.lastWord].store(now, ordering: .relaxed)
    let bound = unsafe own[Self.boundWord].load(ordering: .relaxed)
    let nanoseconds = now &- last
    guard bound != 0, nanoseconds != 0 else { return }
    let target = unsafe cell(Int(bound &- 1))
    unsafe target[Self.runtimeWord].add(nanoseconds, ordering: .relaxed)
    let rate = unsafe own[Self.rateWord].load(ordering: .relaxed)
    guard rate & Self.modelled != 0 else {
      unsafe target[Self.unmodelledWord].add(nanoseconds, ordering: .relaxed)
      return
    }
    let power = rate & 0xffff_ffff
    guard power != 0 else { return }

    // Microwatts times nanoseconds are femtojoules. The split helper keeps
    // the long whole-microjoule part from silently wrapping before the final
    // saturating addition to the public counter.
    let energy = Self.splitEnergy(nanoseconds: nanoseconds, powerMicrowatts: power)
    if energy.microjoules == .max {
      unsafe saturate(target.advanced(by: Self.microjouleWord))
    } else if energy.microjoules != 0 {
      unsafe addMicrojoules(energy.microjoules, to: target)
    }

    // Preserve the sub-microjoule remainder exactly. Concurrent CPUs make
    // the remainder word contention atomic; once enough fractions accumulate,
    // one winner converts them to a whole microjoule with compare-exchange.
    let unit = Self.femtojoulesPerMicrojoule
    let rest = energy.femtojoules
    guard rest != 0 else { return }
    var held = unsafe target[Self.femtojouleWord].add(rest, ordering: .relaxed).newValue
    while held >= unit {
      let (exchanged, original) = unsafe target[Self.femtojouleWord].compareExchange(
        expected: held, desired: held % unit, ordering: .relaxed)
      if exchanged {
        unsafe addMicrojoules(held / unit, to: target)
        break
      }
      held = original
    }
  }

  // Invariant: `target` is the validated account cell passed by `charge`.
  @_semantics("tarwin.context.any")
  private func addMicrojoules(_ amount: UInt64, to target: UnsafeMutablePointer<Atomic<UInt64>>) {
    let (old, new) = unsafe target[Self.microjouleWord].add(amount, ordering: .relaxed)
    if new < old { unsafe saturate(target.advanced(by: Self.microjouleWord)) }
  }

  // Invariant: `word` is one word inside a validated account cell.
  @_semantics("tarwin.context.any")
  private func saturate(_ word: UnsafeMutablePointer<Atomic<UInt64>>) {
    unsafe word.pointee.store(.max, ordering: .relaxed)
  }
}
