import TarwinSchedEnergy

/// Battery-usage access serialized with the scheduler's process-energy run
/// book.
///
/// `SchedulerEnergyAccountOwner` is object-owner state outside the dispatch
/// machine, but exact instant sampling reads CPU slots which dispatch hooks
/// mutate under the scheduler lock. These composition operations therefore
/// enter the scheduler, take one Monotonic instant inside that serialization,
/// sample or copy one bounded page, and leave before any caller-side export
/// continuation runs. The instant projection itself remains read-only: open
/// CPU intervals are committed once at their real dispatch or settle boundary.
extension KernelScheduler {
  /// Sample one process-energy account at the scheduler-Monotonic instant
  /// observed under the scheduler lock. The result includes exact open CPU
  /// intervals when their inverse CPU evidence is coherent; contradictory
  /// evidence is returned as committed usage plus `unavailable`, never as a
  /// silently partial exact sample.
  ///
  /// This operation does not scan machine CPUs or the owner's process-table
  /// capacity. Its cost is bounded by the CPUs currently bound to this one
  /// account plus the constant completed-cell drain.
  // Invariant: `owner` serializes all access to its object tables. This
  // method provides the additional run-book boundary serialization for the
  // instant projection. It must not be called while the caller already holds
  // the scheduler lock.
  @_semantics("tarwin.context.any")
  public func sampleEnergyAccount(
    _ account: SchedulerEnergyAccount,
    from owner: inout SchedulerEnergyAccountOwner
  ) -> SchedulerEnergyUsageSample? {
    let mask = enter()
    let result = owner.sample(account, at: monotonic())
    leave(mask)
    return result
  }

  /// Copy one bounded page of live process-energy accounts, oldest first,
  /// at one scheduler-Monotonic instant observed under the scheduler lock.
  /// The cursor contract is `SchedulerEnergyAccountOwner.accounts`: zero
  /// starts at the oldest account, a nonzero cursor continues after the
  /// previously exported generationed slot, and a zero result ends the scan.
  ///
  /// `yield` runs while the scheduler lock is held and must therefore be a
  /// bounded fixed-memory copy into the caller's export page. It must not
  /// allocate, sleep, take another lock or reenter the scheduler. Rows whose
  /// inverse CPU evidence is contradictory are still yielded with
  /// `unavailable` and committed usage; dropping one would publish a live
  /// process as zero-energy work.
  // Invariant: as `sampleEnergyAccount`. `limit` is chosen by the caller as
  // its bounded export page size; the callback upholds the fixed-memory
  // lock-held contract above.
  @_semantics("tarwin.context.any")
  public func energyAccountPage(
    from owner: inout SchedulerEnergyAccountOwner,
    after cursor: UInt64, limit: Int,
    yield: (SchedulerEnergyAccountReport) -> Void
  ) -> UInt64? {
    let mask = enter()
    let result = owner.accounts(after: cursor, limit: limit, at: monotonic(), yield: yield)
    leave(mask)
    return result
  }
}
