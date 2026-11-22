#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_clock_physical_ticks")
  @_semantics("tarwin.context.any")
  private func physicalTicks() -> UInt64
  @_extern(c, "tarwin_clock_physical_compare")
  @_semantics("tarwin.context.any")
  private func physicalCompare(_ value: UInt64)
  @_extern(c, "tarwin_clock_physical_disarm")
  @_semantics("tarwin.context.any")
  private func physicalDisable()

  /// On the current CPU, with IRQs masked and exclusive ownership of the
  /// EL2 physical timer. Tarwin's VHE host kernel uses CNTHP and the physical
  /// counter: the virtual timer/counter pair remains lower-exception-level or
  /// explicitly offset composition state, never implicit host time authority.
  /// No deadline means no tick. Refusal also removes any old compare.
  @_semantics("tarwin.context.any")
  public func setArmPhysicalDeadline(_ ns: UInt64?, clock: SystemClocks) -> Bool {
    guard let ns else { return setArmPhysicalCompare(nil) }
    let now = physicalTicks()
    guard let target = clock.compareValue(forMonotonic: ns, counter: now) else {
      physicalDisable()
      return false
    }
    return setArmPhysicalCompare(target)
  }

  /// Apply an absolute scheduling decision under the same ownership rules.
  /// The architectural compare is signed-wraparound, so a target more than
  /// Int64.max ticks in the future would already look expired; refuse it
  /// rather than manufacturing an immediate interrupt.
  @_semantics("tarwin.context.any")
  public func setArmPhysicalCompare(_ target: UInt64?) -> Bool {
    physicalDisable()
    guard let target else { return true }
    let now = physicalTicks()
    guard target <= now || target - now <= UInt64(Int64.max) else { return false }
    physicalCompare(max(now, target))
    return true
  }
#endif
