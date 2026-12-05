private func energySum(_ a: UInt64, _ b: UInt64) -> UInt64 {
  let (n, overflow) = a.addingReportingOverflow(b)
  return overflow ? .max : n
}

public enum EnergySource { case gpu, display, radio }

public struct EnergyUsage: Equatable {
  public fileprivate(set) var cpu = ProcessEnergy()
  public fileprivate(set) var runtimeNs: UInt64 = 0, unmodelledNs: UInt64 = 0
  public fileprivate(set) var gpu: UInt64 = 0, display: UInt64 = 0, radio: UInt64 = 0
  public fileprivate(set) var lostReports: UInt64 = 0
  public var microjoules: UInt64 {
    energySum(energySum(cpu.microjoules, gpu), energySum(display, radio))
  }
  fileprivate mutating func add(_ amount: UInt64, from source: EnergySource) {
    switch source {
    case .gpu: gpu = energySum(gpu, amount)
    case .display: display = energySum(display, amount)
    case .radio: radio = energySum(radio, amount)
    }
  }
}

/// Tokens are kernel-private. The object table retains the account for each
/// process and resolves the reporting port to a counter; wire IDs grant no access.
public struct EnergyAccount: Equatable, Sendable {
  let book: UInt64, generation: UInt64, slot: Int
}
public struct EnergyCounter: Equatable {
  fileprivate let book: UInt64, generation: UInt64, slot: Int
}

/// One settled process-energy row in the power service's battery-usage view.
/// `processSlot` is the object-table slot the kernel composition supplied to
/// `openProcess`; the opaque account token remains proof of the generation.
public struct EnergyAccountReport: Equatable {
  public let account: EnergyAccount
  public let processSlot: Int
  public let usage: EnergyUsage
  /// The row's CPU accounting could not be settled (for example because a
  /// CPU clock input regressed), so `usage` is what the account held at its
  /// last boundary rather than an exact sample. Never silently republish
  /// such a row as zero-energy work.
  public let unavailable: Bool

  public init(
    account: EnergyAccount, processSlot: Int, usage: EnergyUsage, unavailable: Bool = false
  ) {
    self.account = account
    self.processSlot = processSlot
    self.usage = usage
    self.unavailable = unavailable
  }
}

/// Counts from one battery-usage scan. An unavailable row is never silently
/// treated as zero energy: the service can retry or surface the accounting
/// gap instead of publishing a falsely low battery report.
public struct EnergyAccountScan: Equatable {
  public let activeAccounts: Int
  public let sampledAccounts: Int
  public let unavailableAccounts: Int

  public init(activeAccounts: Int, sampledAccounts: Int, unavailableAccounts: Int) {
    self.activeAccounts = activeAccounts
    self.sampledAccounts = sampledAccounts
    self.unavailableAccounts = unavailableAccounts
  }
}

public struct EnergyAccountSlot {
  fileprivate var generation: UInt64 = 0, usage: EnergyUsage?
  /// Inverse fixed-storage indexes used by sampling and teardown. They keep
  /// those operations proportional to the CPUs and counters attributed to
  /// this process rather than to every CPU or driver slot in the machine.
  fileprivate var activeCPUs: Int = 0, activeCounters: Int = 0
  fileprivate var cpuHead: Int = -1
  /// Intrusive open-account list. Battery usage reporting follows live process
  /// accounts rather than scanning empty capacity or recycled account history.
  fileprivate var activePrevious: Int = -1, activeNext: Int = -1
  public init() {}
}
public struct EnergyCPUSlot {
  fileprivate var account: EnergyAccount?, last: UInt64 = 0, microwatts: UInt32?
  fileprivate var previousForAccount: Int = -1, nextForAccount: Int = -1
  public init() {}
}
public struct EnergyCounterSlot {
  fileprivate var generation: UInt64 = 0, account: EnergyAccount?, source = EnergySource.gpu
  fileprivate var sequence: UInt64 = 0, total: UInt64 = 0
  public init() {}
}

/// Single serialized ledger. Supply disjoint, initialized, zero-state slabs,
/// pinned until shutdown, and a fresh non-reused kernel instance identity.
public struct EnergyLedger: ~Copyable {
  private let book: UInt64, accounts: UnsafeMutableBufferPointer<EnergyAccountSlot>
  private let cpus: UnsafeMutableBufferPointer<EnergyCPUSlot>,
    counters: UnsafeMutableBufferPointer<EnergyCounterSlot>
  private var activeHead: Int = -1, activeTail: Int = -1
  public private(set) var activeAccountCount: Int = 0
  /// How many process accounts the pinned table can hold.
  public var accountCapacity: Int { accounts.count }
  /// Where the CPUs add run time when the dispatch path does not go
  /// through this book's serialization.
  private let runs: EnergyRunBook?
  public init?(
    id: UInt64, accounts: UnsafeMutableBufferPointer<EnergyAccountSlot>,
    cpus: UnsafeMutableBufferPointer<EnergyCPUSlot>,
    counters: UnsafeMutableBufferPointer<EnergyCounterSlot>
  ) {
    guard id != 0, accounts.count > 0, cpus.count > 0 else { return nil }
    for i in 0..<accounts.count
    where accounts[i].generation != 0 || accounts[i].usage != nil
      || accounts[i].activeCPUs != 0 || accounts[i].activeCounters != 0
      || accounts[i].cpuHead != -1
      || accounts[i].activePrevious != -1 || accounts[i].activeNext != -1
    {
      return nil
    }
    for i in 0..<cpus.count
    where cpus[i].account != nil || cpus[i].last != 0
      || cpus[i].previousForAccount != -1 || cpus[i].nextForAccount != -1
    { return nil }
    for i in 0..<counters.count where counters[i].generation != 0 || counters[i].account != nil {
      return nil
    }
    book = id
    self.accounts = accounts
    self.cpus = cpus
    self.counters = counters
    runs = nil
  }

  /// A ledger whose CPUs account run time in `runs`, each on its own,
  /// instead of through `switchCPU` under this book's serialization: the
  /// form for a kernel with more than one CPU. `runs` is a fresh book made
  /// with the same `id` and at least as many accounts. Everything else is
  /// as for the other initializer; `switchCPU` of this ledger refuses, and
  /// a sample holds what each CPU added up to its last boundary.
  public init?(
    id: UInt64, accounts: UnsafeMutableBufferPointer<EnergyAccountSlot>, runs: EnergyRunBook,
    counters: UnsafeMutableBufferPointer<EnergyCounterSlot>
  ) {
    guard id != 0, accounts.count > 0, runs.id == id, runs.accountCount >= accounts.count,
      runs.isFresh
    else { return nil }
    for i in 0..<accounts.count
    where accounts[i].generation != 0 || accounts[i].usage != nil
      || accounts[i].activeCPUs != 0 || accounts[i].activeCounters != 0
      || accounts[i].cpuHead != -1
      || accounts[i].activePrevious != -1 || accounts[i].activeNext != -1
    {
      return nil
    }
    for i in 0..<counters.count where counters[i].generation != 0 || counters[i].account != nil {
      return nil
    }
    book = id
    self.accounts = accounts
    cpus = UnsafeMutableBufferPointer(start: nil, count: 0)
    self.counters = counters
    self.runs = runs
  }

  /// Move what the CPUs added to the account's cell into its usage.
  private mutating func absorb(_ slot: Int) {
    guard let runs else { return }
    let added = runs.drain(slot)
    var u = accounts[slot].usage!
    u.runtimeNs = energySum(u.runtimeNs, added.runtimeNs)
    u.unmodelledNs = energySum(u.unmodelledNs, added.unmodelledNs)
    u.cpu.addDevice(added.microjoules)
    // Both terms are far below 2^63: the usage's part is under one
    // microjoule and a cell's is under one per CPU.
    let part = u.cpu.fraction &+ added.femtojoules
    u.cpu.addDevice(part / 1_000_000_000)
    u.cpu.fraction = part % 1_000_000_000
    accounts[slot].usage = u
  }
  private func live(_ a: EnergyAccount) -> Bool {
    a.book == book && accounts.indices.contains(a.slot)
      && accounts[a.slot].generation == a.generation
      && accounts[a.slot].usage != nil
  }
  private mutating func linkAccount(_ slot: Int) {
    accounts[slot].activePrevious = activeTail
    accounts[slot].activeNext = -1
    if activeTail >= 0 {
      accounts[activeTail].activeNext = slot
    } else {
      activeHead = slot
    }
    activeTail = slot
    activeAccountCount += 1
  }

  private mutating func unlinkAccount(_ slot: Int) {
    let previous = accounts[slot].activePrevious
    let next = accounts[slot].activeNext
    if previous >= 0 {
      accounts[previous].activeNext = next
    } else {
      activeHead = next
    }
    if next >= 0 {
      accounts[next].activePrevious = previous
    } else {
      activeTail = previous
    }
    accounts[slot].activePrevious = -1
    accounts[slot].activeNext = -1
    activeAccountCount -= 1
  }

  /// Open the account of the process the composition keeps at `slot`. A
  /// slot of 2^24 or more is refused because the paging cursor of
  /// `accounts(after:limit:at:yield:)` packs a slot in 24 bits.
  public mutating func openProcess(at slot: Int) -> EnergyAccount? {
    guard slot < 1 << 24, accounts.indices.contains(slot), accounts[slot].usage == nil,
      accounts[slot].generation != .max
    else { return nil }
    accounts[slot].generation += 1
    accounts[slot].usage = EnergyUsage()
    linkAccount(slot)
    runs?.open(slot, generation: accounts[slot].generation)
    return EnergyAccount(book: book, generation: accounts[slot].generation, slot: slot)
  }
  private mutating func settle(_ i: Int, to now: UInt64) {
    if let a = cpus[i].account {
      let ns = now - cpus[i].last
      var u = accounts[a.slot].usage!
      u.runtimeNs = energySum(u.runtimeNs, ns)
      if let rate = cpus[i].microwatts {
        u.cpu.addCpu(ns, rate)
      } else {
        u.unmodelledNs = energySum(u.unmodelledNs, ns)
      }
      accounts[a.slot].usage = u
    }
    cpus[i].last = now
  }
  private mutating func linkCPU(_ cpu: Int, to account: EnergyAccount) {
    let head = accounts[account.slot].cpuHead
    cpus[cpu].previousForAccount = -1
    cpus[cpu].nextForAccount = head
    if head >= 0 { cpus[head].previousForAccount = cpu }
    accounts[account.slot].cpuHead = cpu
    accounts[account.slot].activeCPUs += 1
  }

  private mutating func unlinkCPU(_ cpu: Int, from account: EnergyAccount) {
    let previous = cpus[cpu].previousForAccount
    let next = cpus[cpu].nextForAccount
    if previous >= 0 {
      cpus[previous].nextForAccount = next
    } else {
      accounts[account.slot].cpuHead = next
    }
    if next >= 0 { cpus[next].previousForAccount = previous }
    cpus[cpu].previousForAccount = -1
    cpus[cpu].nextForAccount = -1
    accounts[account.slot].activeCPUs -= 1
  }

  /// Call on dispatch, observed frequency change and entry to idle. Zero is
  /// the idle sentinel, never a running frequency: a process interval at zero
  /// hertz is invalid rather than unmodelled work. An unknown nonzero OPP
  /// records unmodelled time instead of silently using the previous rate.
  public mutating func switchCPU(
    _ i: Int, at now: UInt64, to next: EnergyAccount?,
    frequencyHz: UInt64, model: (Int, UInt64) -> UInt32?
  ) -> Bool {
    if let next, !live(next) { return false }
    guard cpus.indices.contains(i), now >= cpus[i].last,
      (next == nil) == (frequencyHz == 0)
    else { return false }
    let previous = cpus[i].account
    settle(i, to: now)
    if previous != next {
      if let previous { unlinkCPU(i, from: previous) }
      if let next { linkCPU(i, to: next) }
    }
    cpus[i].account = next
    cpus[i].microwatts = next == nil || frequencyHz == 0 ? nil : model(i, frequencyHz)
    return true
  }
  /// The caller validates both the driver slot and the retained process's
  /// work context. Bind a cumulative, per-context microjoule counter; never
  /// attribute an entire device's shared energy counter to a single process.
  public mutating func bindCounter(
    at i: Int, for a: EnergyAccount, source: EnergySource, baseline: UInt64
  ) -> EnergyCounter? {
    guard live(a), counters.indices.contains(i), counters[i].account == nil,
      counters[i].generation != .max
    else { return nil }
    counters[i].generation += 1
    counters[i].account = a
    counters[i].source = source
    counters[i].sequence = 0
    counters[i].total = baseline
    accounts[a.slot].activeCounters += 1
    return EnergyCounter(book: book, generation: counters[i].generation, slot: i)
  }
  private func liveCounter(_ c: EnergyCounter) -> Bool {
    c.book == book && counters.indices.contains(c.slot)
      && counters[c.slot].generation == c.generation
      && counters[c.slot].account != nil
  }
  public mutating func report(_ c: EnergyCounter, sequence: UInt64, cumulative: UInt64) -> Bool {
    guard liveCounter(c) else { return false }
    let s = counters[c.slot]
    guard sequence > s.sequence, cumulative >= s.total, let a = s.account else { return false }
    accounts[a.slot].usage!.add(cumulative - s.total, from: s.source)
    counters[c.slot].sequence = sequence
    counters[c.slot].total = cumulative
    return true
  }
  /// A terminal report is folded exactly once; if it is malformed, retain
  /// the binding. On slot loss the trusted teardown path records the gap.
  public mutating func finish(_ c: EnergyCounter, sequence: UInt64, cumulative: UInt64) -> Bool {
    guard report(c, sequence: sequence, cumulative: cumulative) else { return false }
    if let account = counters[c.slot].account { accounts[account.slot].activeCounters -= 1 }
    counters[c.slot].account = nil
    return true
  }
  public mutating func lost(_ c: EnergyCounter) -> Bool {
    guard liveCounter(c), let a = counters[c.slot].account else { return false }
    let gaps = accounts[a.slot].usage!.lostReports
    accounts[a.slot].usage!.lostReports = energySum(gaps, 1)
    accounts[a.slot].activeCounters -= 1
    counters[c.slot].account = nil
    return true
  }
  public mutating func sample(_ a: EnergyAccount, at now: UInt64) -> EnergyUsage? {
    guard live(a) else { return nil }
    absorb(a.slot)
    var cpu = accounts[a.slot].cpuHead
    var seen = 0
    while cpu >= 0 {
      guard cpus.indices.contains(cpu), seen < accounts[a.slot].activeCPUs else { return nil }
      if cpus[cpu].last > now { return nil }
      seen += 1
      cpu = cpus[cpu].nextForAccount
    }
    guard seen == accounts[a.slot].activeCPUs else { return nil }
    cpu = accounts[a.slot].cpuHead
    while cpu >= 0 {
      let next = cpus[cpu].nextForAccount
      settle(cpu, to: now)
      cpu = next
    }
    return accounts[a.slot].usage
  }

  /// Sample every open process account at one Boot-time instant for the power
  /// service's battery-usage report. The open-account intrusive list keeps the
  /// scan proportional to live processes; empty fixed slots and accounts already
  /// closed after final export are never visited. Rows whose CPU accounting is
  /// unavailable (for example because a CPU clock input regressed) are counted
  /// rather than being republished as zero-energy work. `yield` is serialized
  /// with the ledger and must not mutate it.
  @discardableResult
  public mutating func sampleActiveAccounts(
    at now: UInt64, yield: (EnergyAccountReport) -> Void
  ) -> EnergyAccountScan {
    var active = 0
    var sampled = 0
    var unavailable = 0
    var slot = activeHead
    while slot >= 0 {
      let current = slot
      slot = accounts[current].activeNext
      guard accounts[current].usage != nil else { continue }
      active += 1
      let account = EnergyAccount(
        book: book, generation: accounts[current].generation, slot: current)
      if let usage = sample(account, at: now) {
        sampled += 1
        yield(EnergyAccountReport(account: account, processSlot: current, usage: usage))
      } else {
        unavailable += 1
      }
    }
    return EnergyAccountScan(
      activeAccounts: active, sampledAccounts: sampled, unavailableAccounts: unavailable)
  }
  /// One page of open process accounts, oldest first, each settled to the
  /// same Boot-time instant, for the power service's battery-usage export
  /// (decision PW-115). The cursor packs the generation in its high 40 bits
  /// and the process slot in its low 24, so a slot index of 2^24 or more can
  /// never be paged and `openProcess` refuses it; zero means the first page.
  /// The answer is the cursor of the next page, zero when the list ended, and
  /// nil when the cursor names an account that has closed or been recycled
  /// since — the reader starts again from zero rather than trust a page that
  /// skipped rows. A row whose CPU accounting cannot be settled is yielded
  /// with `unavailable` set and the usage the account last held, never
  /// dropped: a missing row would be a silently zero-energy process. The walk
  /// follows the open-account list, so a page's cost is the page's rows and
  /// their CPUs, never empty capacity or closed history.
  public mutating func accounts(
    after cursor: UInt64, limit: Int, at now: UInt64,
    yield: (EnergyAccountReport) -> Void
  ) -> UInt64? {
    var slot = activeHead
    if cursor != 0 {
      let cursorSlot = Int(cursor & 0xff_ffff)
      let cursorGeneration = cursor >> 24
      guard accounts.indices.contains(cursorSlot),
        accounts[cursorSlot].generation == cursorGeneration,
        accounts[cursorSlot].usage != nil
      else { return nil }
      slot = accounts[cursorSlot].activeNext
    }
    var last = cursor
    var yielded = 0
    while slot >= 0, yielded < limit {
      let current = slot
      slot = accounts[current].activeNext
      guard let held = accounts[current].usage else { continue }
      let generation = accounts[current].generation
      let account = EnergyAccount(book: book, generation: generation, slot: current)
      if let usage = sample(account, at: now) {
        yield(EnergyAccountReport(account: account, processSlot: current, usage: usage))
      } else {
        yield(
          EnergyAccountReport(
            account: account, processSlot: current, usage: held, unavailable: true))
      }
      last = (generation << 24) | UInt64(current)
      yielded += 1
    }
    return slot >= 0 ? last : 0
  }

  /// Close the open account at `slot`, answering its final summary; nil
  /// when no account is open there or a CPU interval or driver counter
  /// still binds it. The token never leaves the kernel, so a caller that
  /// knows the slot needs no other proof.
  public mutating func closeProcess(at slot: Int) -> EnergyUsage? {
    guard accounts.indices.contains(slot), accounts[slot].usage != nil else { return nil }
    let account = EnergyAccount(book: book, generation: accounts[slot].generation, slot: slot)
    return close(account)
  }

  /// Archive the returned summary before recycling the process slot. A live
  /// device binding or CPU interval prevents reuse even after process exit.
  /// The inverse counts make that proof direct rather than a scan of every
  /// CPU and driver counter in the machine.
  public mutating func close(_ a: EnergyAccount) -> EnergyUsage? {
    guard live(a), accounts[a.slot].activeCPUs == 0, accounts[a.slot].activeCounters == 0
    else { return nil }
    if let runs {
      // Closed to new runs first; a CPU still running for the process
      // keeps the account open.
      guard runs.retire(a.slot) else { return nil }
      absorb(a.slot)
    }
    let u = accounts[a.slot].usage
    unlinkAccount(a.slot)
    accounts[a.slot].usage = nil
    return u
  }
}
