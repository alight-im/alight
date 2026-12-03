import Synchronization

/// Run time per frequency on the dispatch path (Tarwin §26.5), without a
/// lock shared between CPUs.
///
/// `EnergyLedger.switchCPU` is one serialized book: every CPU that
/// switches takes the same lock. A run book is what a kernel with more
/// than one CPU calls instead. Each CPU owns one slot and is the only
/// one to touch it; what a thread used is added to its process's cell
/// with atomic additions, so a switch reads and writes the CPU's own slot
/// and the cells of the two processes involved and nothing else. The
/// ledger takes what the cells hold when the power service samples an
/// account or the account closes (`EnergyLedger.init(id:accounts:runs:counters:)`).
///
/// A CPU adds the interval it is in at its next boundary: a switch, a
/// frequency change, or `settle`, which the composition calls on every
/// scheduler tick of a running CPU. A sample therefore lacks at most the
/// time since each CPU's last boundary, and nothing once the process has
/// left the CPUs.
///
/// The clock is the one the caller passes, the same on every CPU (the
/// scheduler's Monotonic time); only differences on one CPU are used.
public struct EnergyRunBook: @unchecked Sendable {
  private static var wordsPerSlot: Int { 8 }
  private static var femtojoulesPerMicrojoule: UInt64 { 1_000_000_000 }
  private static var modelled: UInt64 { 1 << 32 }

  // Cell words.
  private static var generationWord: Int { 0 }
  private static var runningWord: Int { 1 }
  private static var runtimeWord: Int { 2 }
  private static var unmodelledWord: Int { 3 }
  private static var microjouleWord: Int { 4 }
  private static var femtojouleWord: Int { 5 }
  // CPU words.
  private static var boundWord: Int { 0 }
  private static var boundGenerationWord: Int { 1 }
  private static var lastWord: Int { 2 }
  private static var rateWord: Int { 3 }

  /// One cache line for each account and each CPU, so that two CPUs
  /// share a line only when they run the same process.
  public static func byteCount(accountCount: Int, cpuCount: Int) -> Int? {
    guard accountCount > 0, cpuCount > 0 else { return nil }
    let (slots, first) = accountCount.addingReportingOverflow(cpuCount)
    let (bytes, second) = slots.multipliedReportingOverflow(by: wordsPerSlot &* 8)
    return first || second ? nil : bytes
  }

  /// The identity of the ledger whose accounts this book charges.
  public let id: UInt64
  public let accountCount: Int
  public let cpuCount: Int
  private let cells: UnsafeMutablePointer<Atomic<UInt64>>
  private let cpus: UnsafeMutablePointer<Atomic<UInt64>>

  /// `memory` is at least `byteCount` bytes, aligned to 64 bytes or more,
  /// pinned until shutdown and used by nothing else. It is cleared here.
  public init?(
    id: UInt64, memory: UnsafeMutableRawBufferPointer, accountCount: Int, cpuCount: Int
  ) {
    guard id != 0, let bytes = Self.byteCount(accountCount: accountCount, cpuCount: cpuCount),
      let base = memory.baseAddress, memory.count >= bytes, UInt(bitPattern: base) & 63 == 0,
      MemoryLayout<Atomic<UInt64>>.stride == 8
    else { return nil }
    let words = bytes / 8
    let all = base.bindMemory(to: Atomic<UInt64>.self, capacity: words)
    for index in 0..<words { all.advanced(by: index).initialize(to: Atomic(0)) }
    self.id = id
    self.accountCount = accountCount
    self.cpuCount = cpuCount
    cells = all
    cpus = all.advanced(by: accountCount &* Self.wordsPerSlot)
  }

  private func cell(_ slot: Int) -> UnsafeMutablePointer<Atomic<UInt64>> {
    cells.advanced(by: slot &* Self.wordsPerSlot)
  }

  private func slot(_ cpu: Int) -> UnsafeMutablePointer<Atomic<UInt64>> {
    cpus.advanced(by: cpu &* Self.wordsPerSlot)
  }

  // MARK: The owning CPU

  /// The dispatch boundary of `cpu`, called on that CPU with preemption
  /// off: the interval since its last boundary is added to the process it
  /// ran for, and the CPU runs for `next` at `frequencyHz` from `now`.
  /// `next` is the process of the thread that owns the scheduling context
  /// (the caller's during a donated call), or nil when the CPU idles or
  /// runs a thread no process is charged for; zero hertz goes with nil
  /// and with nothing else. `model` gives the power of this CPU at a
  /// frequency, or nil for a frequency the model does not have, whose
  /// time is then counted as unmodelled.
  ///
  /// False, with nothing changed, when `now` is before the CPU's last
  /// boundary, when the pairing is wrong, or when `next` is not an open
  /// account of this book's ledger.
  public func switchCPU(
    _ cpu: Int, at now: UInt64, to next: EnergyAccount?, frequencyHz: UInt64,
    model: (Int, UInt64) -> UInt32?
  ) -> Bool {
    guard cpu >= 0, cpu < cpuCount, (next == nil) == (frequencyHz == 0) else { return false }
    let own = slot(cpu)
    guard now >= own[Self.lastWord].load(ordering: .relaxed) else { return false }
    let bound = own[Self.boundWord].load(ordering: .relaxed)
    let boundGeneration = own[Self.boundGenerationWord].load(ordering: .relaxed)
    var same = false
    if let next {
      guard next.book == id, next.slot >= 0, next.slot < accountCount, next.generation != 0
      else { return false }
      same = bound == UInt64(next.slot) &+ 1 && boundGeneration == next.generation
      if !same {
        // Counted as running before the generation is read, and the
        // ledger clears the generation before it reads the count: one of
        // the two sees the other (see `retire`).
        let target = cell(next.slot)
        target[Self.runningWord].add(1, ordering: .sequentiallyConsistent)
        guard target[Self.generationWord].load(ordering: .sequentiallyConsistent)
          == next.generation
        else {
          target[Self.runningWord].subtract(1, ordering: .sequentiallyConsistent)
          return false
        }
      }
    }
    charge(own, to: now)
    if !same {
      if bound != 0 {
        // After the charge: an account with no running CPU has everything.
        cell(Int(bound &- 1))[Self.runningWord].subtract(1, ordering: .sequentiallyConsistent)
      }
      if let next {
        own[Self.boundWord].store(UInt64(next.slot) &+ 1, ordering: .relaxed)
        own[Self.boundGenerationWord].store(next.generation, ordering: .relaxed)
      } else {
        own[Self.boundWord].store(0, ordering: .relaxed)
        own[Self.boundGenerationWord].store(0, ordering: .relaxed)
      }
    }
    own[Self.rateWord].store(rate(cpu, frequencyHz, model), ordering: .relaxed)
    return true
  }

  /// The frequency of `cpu` changed at `now` while it kept running the
  /// same thread; called on that CPU. An idle CPU has no rate to change
  /// and only moves its boundary. False, with nothing changed, when `now`
  /// is before the last boundary or `frequencyHz` is zero on a CPU that
  /// runs for a process.
  public func frequencyChanged(
    cpu: Int, at now: UInt64, frequencyHz: UInt64, model: (Int, UInt64) -> UInt32?
  ) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let own = slot(cpu)
    guard now >= own[Self.lastWord].load(ordering: .relaxed) else { return false }
    let running = own[Self.boundWord].load(ordering: .relaxed) != 0
    guard !running || frequencyHz != 0 else { return false }
    charge(own, to: now)
    if running { own[Self.rateWord].store(rate(cpu, frequencyHz, model), ordering: .relaxed) }
    return true
  }

  /// Add the interval `cpu` is in to its process and start the next at
  /// `now`; called on that CPU, from the scheduler tick. False when `now`
  /// is before the last boundary.
  public func settle(cpu: Int, at now: UInt64) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let own = slot(cpu)
    guard now >= own[Self.lastWord].load(ordering: .relaxed) else { return false }
    charge(own, to: now)
    return true
  }

  /// The process slot `cpu` runs for, as its owner last recorded it.
  public func boundProcessSlot(cpu: Int) -> Int? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let bound = slot(cpu)[Self.boundWord].load(ordering: .relaxed)
    return bound == 0 ? nil : Int(bound &- 1)
  }

  private func rate(_ cpu: Int, _ frequencyHz: UInt64, _ model: (Int, UInt64) -> UInt32?)
    -> UInt64
  {
    guard frequencyHz != 0, let power = model(cpu, frequencyHz) else { return 0 }
    return Self.modelled | UInt64(power)
  }

  private func charge(_ own: UnsafeMutablePointer<Atomic<UInt64>>, to now: UInt64) {
    let last = own[Self.lastWord].load(ordering: .relaxed)
    own[Self.lastWord].store(now, ordering: .relaxed)
    let bound = own[Self.boundWord].load(ordering: .relaxed)
    let nanoseconds = now &- last
    guard bound != 0, nanoseconds != 0 else { return }
    let target = cell(Int(bound &- 1))
    target[Self.runtimeWord].add(nanoseconds, ordering: .relaxed)
    let rate = own[Self.rateWord].load(ordering: .relaxed)
    guard rate & Self.modelled != 0 else {
      target[Self.unmodelledWord].add(nanoseconds, ordering: .relaxed)
      return
    }
    let power = rate & 0xffff_ffff
    guard power != 0 else { return }
    // Microwatts times nanoseconds are femtojoules. Whole seconds give
    // whole microjoules; the rest of the interval is below 2^62.
    let unit = Self.femtojoulesPerMicrojoule
    let (whole, overflow) = (nanoseconds / unit).multipliedReportingOverflow(by: power)
    let part = (nanoseconds % unit) &* power
    let (microjoules, second) = whole.addingReportingOverflow(part / unit)
    if overflow || second {
      saturate(target.advanced(by: Self.microjouleWord))
    } else if microjoules != 0 {
      addMicrojoules(microjoules, to: target)
    }
    // What is below a microjoule goes to the cell as it is, so that a
    // sample is exact to the femtojoule at every boundary. The word holds
    // less than one microjoule for each CPU adding to it at once, plus one.
    let rest = part % unit
    guard rest != 0 else { return }
    var held = target[Self.femtojouleWord].add(rest, ordering: .relaxed).newValue
    while held >= unit {
      let (exchanged, original) = target[Self.femtojouleWord].compareExchange(
        expected: held, desired: held % unit, ordering: .relaxed)
      if exchanged {
        addMicrojoules(held / unit, to: target)
        break
      }
      held = original
    }
  }

  private func addMicrojoules(_ amount: UInt64, to target: UnsafeMutablePointer<Atomic<UInt64>>) {
    let (old, new) = target[Self.microjouleWord].add(amount, ordering: .relaxed)
    if new < old { saturate(target.advanced(by: Self.microjouleWord)) }
  }

  private func saturate(_ word: UnsafeMutablePointer<Atomic<UInt64>>) {
    word.pointee.store(.max, ordering: .relaxed)
  }

  // MARK: The ledger

  /// True when no cell is open or holds anything: the state a ledger
  /// starts from.
  var isFresh: Bool {
    for word in 0..<accountCount &* Self.wordsPerSlot
    where cells[word].load(ordering: .relaxed) != 0 {
      return false
    }
    return true
  }

  func open(_ slot: Int, generation: UInt64) {
    cell(slot)[Self.generationWord].store(generation, ordering: .sequentiallyConsistent)
  }

  /// Close the cell of `slot` to new runs. False, with the cell still
  /// open, while a CPU runs for it. The process is closed after its
  /// threads are gone, so nothing dispatches it meanwhile; a CPU that
  /// does, during a refused close, may be refused that one run.
  func retire(_ slot: Int) -> Bool {
    let target = cell(slot)
    let generation = target[Self.generationWord].exchange(0, ordering: .sequentiallyConsistent)
    guard target[Self.runningWord].load(ordering: .sequentiallyConsistent) == 0 else {
      target[Self.generationWord].store(generation, ordering: .sequentiallyConsistent)
      return false
    }
    return true
  }

  /// CPUs that run for `slot` now.
  func runningCPUs(_ slot: Int) -> UInt64 {
    cell(slot)[Self.runningWord].load(ordering: .sequentiallyConsistent)
  }

  /// Take what the CPUs added to `slot` since the last call.
  func drain(_ slot: Int) -> (
    runtimeNs: UInt64, unmodelledNs: UInt64, microjoules: UInt64, femtojoules: UInt64
  ) {
    let target = cell(slot)
    return (
      target[Self.runtimeWord].exchange(0, ordering: .relaxed),
      target[Self.unmodelledWord].exchange(0, ordering: .relaxed),
      target[Self.microjouleWord].exchange(0, ordering: .relaxed),
      target[Self.femtojouleWord].exchange(0, ordering: .relaxed)
    )
  }
}
