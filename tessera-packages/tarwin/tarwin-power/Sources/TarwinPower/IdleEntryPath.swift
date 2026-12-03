import Synchronization

/// What an architecture port did with a request to enter one idle state.
public enum IdleStay: Equatable, Sendable {
  /// The CPU was in the state and is running again. `contextLost` says that
  /// power was removed and the port restored the processor's registers; the
  /// caller restores what belongs to it (interrupt controller, timer).
  case stayed(contextLost: Bool)
  /// A wake had already been sent to this CPU, so it did not wait and has
  /// no reason to.
  case woken
  /// The port did not enter the state this time and changed nothing.
  case refused
  /// Firmware or the processor does not take this state at all.
  case rejected
}

/// One CPU's way into its idle states (Tarwin §26.1, §12.7): the
/// architecture's wait instruction, a firmware call, MONITOR/MWAIT. The
/// calling CPU has interrupts masked on entry and on return, and an
/// interrupt that becomes pending ends every state.
public protocol IdleEntryPort {
  /// Whether this CPU can enter a state described this way. Asked once per
  /// state at boot; `enter` is never called with an entry it does not admit.
  func admits(_ entry: IdleEntry) -> Bool
  /// Enter the state and return when the CPU is back. For
  /// `IdleEntry.architectural` the result is `stayed` or `woken`.
  func enter(_ entry: IdleEntry) -> IdleStay
}

/// The idle states each CPU has stopped using, one bit per state in one
/// word per CPU of caller-pinned memory. A CPU withdraws its own states;
/// any CPU may read them or give them back.
public struct IdleStateWithdrawals: ~Copyable {
  /// The most states a CPU can have here.
  public static var widestCount: Int { 64 }

  public static func byteCount(cpuCount: Int) -> Int? {
    guard cpuCount > 0 else { return nil }
    let (bytes, overflow) = cpuCount.multipliedReportingOverflow(by: 8)
    return overflow ? nil : bytes
  }

  private let words: UnsafeMutablePointer<Atomic<UInt64>>
  public let cpuCount: Int

  public init?(initializing memory: UnsafeMutableRawBufferPointer, cpuCount: Int) {
    guard let bytes = Self.byteCount(cpuCount: cpuCount), memory.count >= bytes,
      let base = memory.baseAddress, UInt(bitPattern: base) & 7 == 0,
      MemoryLayout<Atomic<UInt64>>.stride == 8
    else { return nil }
    words = base.bindMemory(to: Atomic<UInt64>.self, capacity: cpuCount)
    self.cpuCount = cpuCount
    for cpu in 0..<cpuCount { words.advanced(by: cpu).initialize(to: Atomic(0)) }
  }

  /// Stop using one state of a CPU. False for a CPU or state out of range.
  public func withdraw(cpu: Int, state: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount, state >= 0, state < Self.widestCount else { return false }
    words[cpu].bitwiseOr(1 << UInt64(state), ordering: .relaxed)
    return true
  }

  public func isWithdrawn(cpu: Int, state: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount, state >= 0, state < Self.widestCount else { return false }
    return words[cpu].load(ordering: .relaxed) & 1 << UInt64(state) != 0
  }

  /// How many of a CPU's states are withdrawn.
  public func withdrawnCount(cpu: Int) -> Int {
    guard cpu >= 0, cpu < cpuCount else { return 0 }
    return words[cpu].load(ordering: .relaxed).nonzeroBitCount
  }

  /// Give a CPU all its states back, after the board changed what made
  /// them fail (new firmware tables, a CPU brought back online).
  public func reinstate(cpu: Int) {
    guard cpu >= 0, cpu < cpuCount else { return }
    words[cpu].store(0, ordering: .relaxed)
  }

  /// The deepest state no deeper than `index` that the CPU still uses, or
  /// nil when `index` and every shallower state are withdrawn.
  func usable(cpu: Int, atOrBelow index: Int) -> Int? {
    let withdrawn = words[cpu].load(ordering: .relaxed)
    let below: UInt64 = index >= 63 ? .max : (1 << UInt64(index + 1)) - 1
    let kept = ~withdrawn & below
    return kept == 0 ? nil : 63 - kept.leadingZeroBitCount
  }
}

/// One completed pass through the idle entry path.
public struct IdleEntryReport: Equatable, Sendable {
  /// The state the stay was counted against in the residency book.
  public let state: Int
  /// How the wait the CPU did ended: in the state tried, or in the
  /// architectural wait when `waitedInstead`.
  public let stay: IdleStay
  /// The CPU waited in the architectural wait because the state that was
  /// tried could not be entered, or because none of its states is left.
  public let waitedInstead: Bool
  /// This pass withdrew the state that was tried.
  public let withdrew: Bool

  /// Power was removed from the CPU during the stay.
  public var contextLost: Bool { stay == .stayed(contextLost: true) }
}

extension CPUIdleStateSet {
  /// Withdraw the states of `cpu` that its port cannot enter, so that the
  /// first idle pass does not find out. Returns how many were withdrawn, or
  /// nil for a CPU outside the set or the withdrawals, or with more states
  /// than the withdrawals hold.
  public func withdrawUnenterable<Port: IdleEntryPort>(
    cpu: Int, port: borrowing Port, withdrawals: borrowing IdleStateWithdrawals
  ) -> Int? {
    let count = count(cpu: cpu)
    guard count != 0, count <= IdleStateWithdrawals.widestCount, cpu < withdrawals.cpuCount
    else { return nil }
    var withdrawn = 0
    for index in 0..<count {
      guard let state = state(cpu: cpu, index: index) else { return nil }
      if !port.admits(state.entry), withdrawals.withdraw(cpu: cpu, state: index) {
        withdrawn += 1
      }
    }
    return withdrawn
  }

  /// Put the calling CPU, `cpu`, in the idle state `index` (the governor's
  /// choice, or `suspendState` for a sleep) and return when it is back.
  ///
  /// The deepest state at or below `index` that the CPU has not withdrawn is
  /// the one tried. A state the port rejects is withdrawn, and the CPU then
  /// waits in the architectural wait, as it does when the port refuses this
  /// once or no state is left; it never returns without having waited unless
  /// a wake was already there. The stay is counted in `book` against the
  /// state tried. `bootNow` reads the Boot clock.
  ///
  /// Nil, with nothing entered, for a CPU or index outside the tables, a CPU
  /// with more states than the withdrawals hold, or a CPU the book already
  /// has idle.
  public func enterIdle<Port: IdleEntryPort>(
    cpu: Int, index: Int, port: borrowing Port, book: borrowing IdleResidencyBook,
    withdrawals: borrowing IdleStateWithdrawals, bootNow: () -> UInt64
  ) -> IdleEntryReport? {
    let count = count(cpu: cpu)
    guard index >= 0, index < count, count <= IdleStateWithdrawals.widestCount,
      cpu < withdrawals.cpuCount
    else { return nil }
    let chosen = withdrawals.usable(cpu: cpu, atOrBelow: index)
    let counted = chosen ?? 0
    guard book.enter(cpu: cpu, state: counted, at: bootNow()) else { return nil }
    var stay = IdleStay.rejected
    if let chosen, let state = state(cpu: cpu, index: chosen) {
      stay = port.enter(state.entry)
    }
    var withdrew = false
    var waitedInstead = false
    switch stay {
    case .stayed, .woken: break
    case .rejected, .refused:
      if let chosen, stay == .rejected {
        withdrew = withdrawals.withdraw(cpu: cpu, state: chosen)
      }
      stay = port.enter(.architectural)
      waitedInstead = true
    }
    _ = book.leave(cpu: cpu, at: bootNow())
    return IdleEntryReport(
      state: counted, stay: stay, waitedInstead: waitedInstead, withdrew: withdrew)
  }
}
