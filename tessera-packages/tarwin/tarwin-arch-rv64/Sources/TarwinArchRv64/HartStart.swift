#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_hsm_present") private func present() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_hsm_status") private func state(_ hart: UInt64) -> UInt64
  @_extern(c, "tarwin_sbi_hsm_start")
  @_semantics("tarwin.context.any")
  private func start(_ hart: UInt64, _ physicalEntry: UInt64, _ opaque: UInt64) -> Int64

  @_semantics("tarwin.context.any")
  public func rvHartStatus(_ hart: UInt64) -> UInt64? {
    guard hart != .max, present() == 1 else { return nil }
    let status = state(hart)
    return rvHartStateValid(status) ? status : nil
  }

  @_semantics("tarwin.context.any")
  public func rvHartIsStopped(_ hart: UInt64) -> Bool {
    rvHartStatus(hart) == 1
  }

  /// The exclusive boot owner supplies a firmware-enumerated hart, a
  /// physical S-mode reset veneer and pinned release/acquire boot data. A
  /// successful SBI call means accepted, not online: await a handshake on
  /// the secondary's own stack before exposing it to the scheduler.
  @_semantics("tarwin.context.any")
  public func startStoppedRvHart(
    _ hart: UInt64, bootHart: UInt64, physicalEntry: UInt64, opaque: UInt64
  ) -> Bool {
    guard rvHartStartInputValid(hart: hart, bootHart: bootHart, physicalEntry: physicalEntry),
      rvHartIsStopped(hart) else { return false }
    return start(hart, physicalEntry, opaque) == 0
  }

  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_hsm_stop") private func stop() -> Int64

  /// Give the running hart back to firmware (HSM `hart_stop`): what a hart
  /// does when it takes the stop IPI or goes offline. The caller has
  /// supervisor interrupts off and holds nothing another hart waits for. A
  /// successful call does not return; the result is the SBI error of one
  /// that was refused, and the hart is then still the caller's to park.
  @_semantics("tarwin.context.any")
  public func stopThisRvHart() -> Int64 {
    guard present() == 1 else { return -2 }
    return stop()
  }
#endif
