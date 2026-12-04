import TarwinSched

// Work-interval scheduling (Tarwin.md section 12.4), as a kernel runs it.
// The WorkInterval object owner serializes the interval with the scheduler
// lock. Its `intervalChanged` hook is `applyWorkIntervalBoostsLocked`, and
// its `memberLeft` hook is `clearWorkIntervalBoostLocked`; neither switches
// a thread because the object may still be borrowed where the hook runs. A
// scheduler-lock wrapper settles the caller's processor after the object
// operation, before it releases the lock.
//
// For every `unsafe` in this file: the storage is what `compose` laid out
// for `cpuCount` processors; a processor index comes from the platform, a
// run queue or a thread's record and is below `cpuCount`; a thread's record
// is the one the platform keeps in the thread, in place while the run
// queues hold the thread, and it is read under the scheduler lock, which
// the caller holds for every `Locked` operation.
extension KernelScheduler {
  /// Raise or clear every member's independent work-interval boost from the
  /// interval's current estimate and deadline. Members are validated before
  /// the first run queue changes; an unknown thread or one no longer resident
  /// makes the whole application fail rather than leaving a partial boost.
  /// Every processor holding a member is told to select again. The caller
  /// holds the scheduler lock and settles its own processor after the object
  /// operation that made this change.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func applyWorkIntervalBoostsLocked(
    _ interval: borrowing WorkInterval, now: UInt64
  ) -> Bool {
    let here = Platform.currentCPU()
    let applied = unsafe coordinator.pointee.applyWorkIntervalBoosts(
      interval, now: now,
      resident: { thread in
        guard let record = unsafe Platform.record(of: thread) else { return nil }
        let resident = unsafe record.pointee.resident
        guard resident >= 0, resident < cpuCount else { return nil }
        return resident
      })
    guard applied else { return false }
    interval.forEachMember { thread in
      guard let record = unsafe Platform.record(of: thread) else { return }
      let resident = unsafe record.pointee.resident
      guard resident >= 0, resident < cpuCount else { return }
      notify(resident, from: here)
    }
    return true
  }

  /// Clear the boost an interval raised for a thread that left it. The
  /// caller holds the scheduler lock and settles its own processor after the
  /// object operation that made this change.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func clearWorkIntervalBoostLocked(_ thread: UInt64, now: UInt64) -> Bool {
    guard let record = unsafe Platform.record(of: thread) else { return false }
    let resident = unsafe record.pointee.resident
    guard resident >= 0, resident < cpuCount,
      unsafe heart(resident).pointee.propagateWorkIntervalBoost(thread, enabled: false, now: now)
    else { return false }
    notify(resident, from: Platform.currentCPU())
    return true
  }

  /// Apply one interval's boost decision and complete the scheduler
  /// operation on the caller's processor. This is the unlocked form for an
  /// owner that does not already hold the scheduler lock; the object-call
  /// hooks use the locked form above.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func applyWorkIntervalBoosts(
    _ interval: borrowing WorkInterval, now: UInt64
  ) -> Bool {
    let mask = enter()
    let cpu = Platform.currentCPU()
    let applied = applyWorkIntervalBoostsLocked(interval, now: now)
    settle(cpu)
    leave(mask)
    return applied
  }

  /// Clear one departing member's boost and complete the scheduler operation
  /// on the caller's processor.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func clearWorkIntervalBoost(_ thread: UInt64, now: UInt64) -> Bool {
    let mask = enter()
    let cpu = Platform.currentCPU()
    let cleared = clearWorkIntervalBoostLocked(thread, now: now)
    settle(cpu)
    leave(mask)
    return cleared
  }
}
