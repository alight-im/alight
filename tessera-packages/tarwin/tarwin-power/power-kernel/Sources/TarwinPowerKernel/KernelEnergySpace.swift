import TarwinPower
import TarwinSync

/// The process-energy ledger and the kernel object identifiers of its
/// accounts, in storage the composition pins for the kernel's life. Reached
/// only through the space, under its lock. The failable initializer accepts
/// `koids` only when it has exactly as many slots as the ledger has accounts;
/// while an account is open its slot
/// holds the koid the composition opened it with, and attribution never
/// depends on a later process-table lookup.
// Invariant: the caller's pinning promise above, taken once; the buffer is
// read and written only under the space's lock.
@safe
public struct KernelEnergyState: ~Copyable {
  var ledger: EnergyLedger
  let koids: UnsafeMutableBufferPointer<UInt64>
  /// Nil unless the attribution table has exactly one slot for every account
  /// the ledger can hold. A shorter table could otherwise be indexed by a
  /// valid account slot; a longer one would hide the composition mistake.
  public init?(
    ledger: consuming EnergyLedger, koids: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard koids.count == ledger.accountCapacity else { return nil }
    self.ledger = ledger
    self.koids = koids
  }
}

/// One row of the battery-usage export: the process the account was opened
/// for, its usage settled to the scan instant, and whether the CPU
/// accounting could be settled at all.
public struct KernelEnergyRow: Equatable {
  public let process: UInt64
  public let usage: EnergyUsage
  public let unavailable: Bool

  public init(process: UInt64, usage: EnergyUsage, unavailable: Bool) {
    self.process = process
    self.usage = usage
    self.unavailable = unavailable
  }
}

/// The kernel's owner of process-energy accounting (Tarwin §26.5: "the
/// kernel estimates each process's energy … the power service exposes it
/// for battery usage reporting"). The composition opens an account for a
/// process with its process-table slot and closes it when the process's
/// threads have left the CPUs; the dispatch path charges run time through
/// `EnergyAccountingMachine` and drivers' per-context energy counters are
/// bound, reported and finished by the composition's device paths, which
/// are the only holders of the kernel-private tokens. What crosses the wire
/// is the read side alone: `Power.energyAccounts` (decision PW-115) pages
/// the open accounts for the power service's battery-usage report.
///
/// One spin lock covers the ledger and the koid table. It is taken with
/// nothing else held and nothing is called under it; settling an account's
/// CPU intervals is the ledger's own arithmetic.
@safe
public struct KernelEnergySpace: ~Copyable, @unchecked Sendable {
  private let state: UnsafeMutablePointer<KernelEnergyState>
  private let lock = KernelSpinLock()

  /// `state` is pinned for the life of the space and reached only through
  /// it.
  // Invariant: The caller's promise above, taken once.
  public init(state: UnsafeMutablePointer<KernelEnergyState>) {
    unsafe self.state = state
  }

  /// The ledger with the lock held: the dispatch path's accounting machine
  /// and the device paths' counter reports serialize here. The body must
  /// not sleep or reenter the space.
  // Invariant: `state` is the pinned state; the lock makes the access
  // exclusive.
  public func withLedger<R>(_ body: (inout EnergyLedger) -> R) -> R {
    lock.lock()
    let result = unsafe body(&state.pointee.ledger)
    lock.unlock()
    return result
  }

  /// Open the account of a created process. `slot` is the composition's
  /// process-table slot, which the ledger's paging cursor packs in 24 bits;
  /// `koid` is the process's kernel object identifier, fixed here so a
  /// recycled process slot never misattributes the account. Nil when the
  /// slot is out of range, already open, or cannot be paged.
  // Invariant: As for `withLedger`; the koid table has the ledger's
  // account count, the initializer's contract.
  public func openProcess(slot: Int, koid: UInt64) -> EnergyAccount? {
    lock.lock()
    let opened = unsafe state.pointee.ledger.openProcess(at: slot)
    if opened != nil {
      unsafe state.pointee.koids[slot] = koid
    }
    lock.unlock()
    return opened
  }

  /// The process's threads have left the CPUs: close its account and answer
  /// the final summary the composition archives before recycling the slot.
  /// Nil while a CPU interval or a driver counter still binds it — the
  /// account stays open and the process keeps being charged.
  // Invariant: As for `withLedger`; the koid of a closed account is cleared
  // under the same hold of the lock, so a recycled slot never borrows the
  // dead process's attribution.
  public func closeProcess(slot: Int) -> EnergyUsage? {
    lock.lock()
    let summary = unsafe state.pointee.ledger.closeProcess(at: slot)
    if summary != nil, unsafe state.pointee.koids.indices.contains(slot) {
      unsafe state.pointee.koids[slot] = 0
    }
    lock.unlock()
    return summary
  }

  /// One page of open accounts, oldest first, settled to `now`; nil for a
  /// stale cursor. The koid each row carries is the one the account was
  /// opened with, copied under the same hold of the lock as the sample.
  // Invariant: As for `withLedger`.
  public func accounts(
    after cursor: UInt64, limit: Int, at now: UInt64, yield: (KernelEnergyRow) -> Void
  ) -> UInt64? {
    lock.lock()
    let next = unsafe state.pointee.ledger.accounts(after: cursor, limit: limit, at: now) {
      report in
      let koid =
        unsafe state.pointee.koids.indices.contains(report.processSlot)
        ? unsafe state.pointee.koids[report.processSlot] : 0
      yield(
        KernelEnergyRow(process: koid, usage: report.usage, unavailable: report.unavailable))
    }
    lock.unlock()
    return next
  }

  /// The number of open accounts. Constant work.
  public var activeAccountCount: Int {
    lock.lock()
    let count = unsafe state.pointee.ledger.activeAccountCount
    lock.unlock()
    return count
  }
}
