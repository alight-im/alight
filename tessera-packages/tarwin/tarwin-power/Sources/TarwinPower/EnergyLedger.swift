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
public struct EnergyAccount: Equatable {
  fileprivate let book: UInt64, generation: UInt64, slot: Int
}
public struct EnergyCounter: Equatable {
  fileprivate let book: UInt64, generation: UInt64, slot: Int
}
public struct EnergyAccountSlot {
  fileprivate var generation: UInt64 = 0, usage: EnergyUsage?
  /// Inverse fixed-storage indexes used by sampling and teardown. They keep
  /// those operations proportional to the CPUs and counters attributed to
  /// this process rather than to every CPU or driver slot in the machine.
  fileprivate var activeCPUs: Int = 0, activeCounters: Int = 0
  fileprivate var cpuHead: Int = -1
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
  }
  private func live(_ a: EnergyAccount) -> Bool {
    a.book == book && accounts.indices.contains(a.slot)
      && accounts[a.slot].generation == a.generation
      && accounts[a.slot].usage != nil
  }
  public mutating func openProcess(at slot: Int) -> EnergyAccount? {
    guard accounts.indices.contains(slot), accounts[slot].usage == nil,
      accounts[slot].generation != .max
    else { return nil }
    accounts[slot].generation += 1
    accounts[slot].usage = EnergyUsage()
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

  /// Call on dispatch, observed frequency change and entry to idle. An unknown
  /// OPP records unmodelled time instead of silently using the previous rate.
  public mutating func switchCPU(
    _ i: Int, at now: UInt64, to next: EnergyAccount?,
    frequencyHz: UInt64, model: (Int, UInt64) -> UInt32?
  ) -> Bool {
    if let next, !live(next) { return false }
    guard cpus.indices.contains(i), now >= cpus[i].last,
      next != nil || frequencyHz == 0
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
  /// Archive the returned summary before recycling the process slot. A live
  /// device binding or CPU interval prevents reuse even after process exit.
  /// The inverse counts make that proof direct rather than a scan of every
  /// CPU and driver counter in the machine.
  public mutating func close(_ a: EnergyAccount) -> EnergyUsage? {
    guard live(a), accounts[a.slot].activeCPUs == 0, accounts[a.slot].activeCounters == 0
    else { return nil }
    let u = accounts[a.slot].usage
    accounts[a.slot].usage = nil
    return u
  }
}
