// Zero disarms IA32_TSC_DEADLINE, so the earliest encodable deadline is 1.
func x64TscDeadlineValue(_ target: UInt64) -> UInt64 {
  max(target, 1)
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_tsc_ticks")
  private func ticks() -> UInt64
  @_extern(c, "tarwin_x64_tsc_deadline")
  private func deadline(_ value: UInt64)
  @_extern(c, "tarwin_x64_tsc_disarm")
  private func disarm()

  /// On the current CPU, with IRQs masked and exclusive ownership of the
  /// local APIC/TSC-deadline pair. CPUID and the invariant-TSC frequency are
  /// established during boot before this entry point is available. A nil or
  /// rejected deadline leaves the deadline MSR disarmed.
  public func setX64TscDeadline(_ ns: UInt64?, clock: SystemClocks) -> Bool {
    guard let ns else { return setX64TscCompare(nil) }
    guard let target = clock.compareValue(forMonotonic: ns, counter: ticks()) else {
      disarm()
      return false
    }
    return setX64TscCompare(target)
  }

  /// Apply an absolute scheduling decision under the same ownership rules.
  public func setX64TscCompare(_ target: UInt64?) -> Bool {
    disarm()
    guard let target else { return true }
    deadline(x64TscDeadlineValue(target))
    return true
  }
#endif
