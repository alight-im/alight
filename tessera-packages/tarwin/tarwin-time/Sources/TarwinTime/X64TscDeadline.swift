#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_tsc_ticks")
  @_semantics("tarwin.context.any")
  private func ticks() -> UInt64
  @_extern(c, "tarwin_x64_tsc_deadline")
  @_semantics("tarwin.context.any")
  private func deadline(_ value: UInt64)
  @_extern(c, "tarwin_x64_tsc_disarm")
  @_semantics("tarwin.context.any")
  private func disarm()

  /// On the current CPU, with IRQs masked and exclusive ownership of the
  /// local APIC/TSC-deadline pair. CPUID and the invariant-TSC frequency are
  /// established during boot before this entry point is available. A nil or
  /// rejected deadline leaves the deadline MSR disarmed.
  @_semantics("tarwin.context.any")
  public func setX64TscDeadline(_ ns: UInt64?, clock: SystemClocks) -> Bool {
    guard let ns else { return setX64TscCompare(nil) }
    guard let target = clock.compareValue(forMonotonic: ns, counter: ticks()) else {
      disarm()
      return false
    }
    return setX64TscCompare(target)
  }

  /// Apply an absolute scheduling decision under the same ownership rules.
  @_semantics("tarwin.context.any")
  public func setX64TscCompare(_ target: UInt64?) -> Bool {
    disarm()
    guard let target else { return true }
    // Zero is the architectural disarm encoding, not an armed immediate
    // deadline. Every nonzero UInt64 value — including UInt64.max — is a
    // representable TSC-deadline compare word.
    guard target != 0 else { return false }
    deadline(target)
    return true
  }
#endif
