import KCore

/// sstatus.SIE, the sie register and the two instructions an idle or
/// spinning hart executes (Tarwin sections 8.6 and 18).
public enum Rv64InterruptEnable {
  /// Supervisor software, timer, external and local counter-overflow
  /// interrupts in sie and sip. Architecturally counter-overflow is maskable,
  /// but Tarwin assigns it to the pseudo-NMI band: the ordinary kernel mask
  /// never clears its sie bit; only a full sstatus.SIE mask holds it back.
  public static let software: UInt64 = 1 << 1
  public static let timer: UInt64 = 1 << 5
  public static let external: UInt64 = 1 << 9
  public static let counterOverflow: UInt64 = 1 << 13
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_mask_interrupts") private func maskAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_restore_interrupts") private func restoreAssembly(_ token: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_read_sstatus") private func readSStatus() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_set_sie") private func setInterruptEnable(_ bits: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_clear_sie") private func clearInterruptEnable(_ bits: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_wfi") private func wfi()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_pause") private func pause()

  /// Turn supervisor interrupts off on this hart and return the sstatus.SIE
  /// bit as it was.
  @_semantics("tarwin.context.any")
  public func rv64MaskInterrupts() -> UInt64 { maskAssembly() }

  /// Set sstatus.SIE again when `token`, a value `rv64MaskInterrupts`
  /// returned on this hart, holds it. A nested mask restores to off.
  @_semantics("tarwin.context.any")
  public func rv64RestoreInterrupts(_ token: UInt64) { restoreAssembly(token) }

  /// Turn supervisor interrupts on. Only code that knows no outer critical
  /// section exists may call it: the first code of a thread, or the idle loop.
  @_semantics("tarwin.context.any")
  public func rv64UnmaskInterrupts() { restoreAssembly(Rv64SStatus.sie) }

  /// Whether supervisor interrupts are on for the caller.
  @_semantics("tarwin.context.any")
  public func rv64InterruptsUnmasked() -> Bool { readSStatus() & Rv64SStatus.sie != 0 }

  /// Enable the interrupt sources in `bits` (`Rv64InterruptEnable`) in sie.
  @_semantics("tarwin.context.any")
  public func rv64EnableInterruptSources(_ bits: UInt64) { setInterruptEnable(bits) }

  /// Disable the interrupt sources in `bits` in sie.
  @_semantics("tarwin.context.any")
  public func rv64DisableInterruptSources(_ bits: UInt64) { clearInterruptEnable(bits) }

  /// PAUSE (Zihintpause): the body of a spin-wait.
  @_semantics("tarwin.context.any")
  public func rv64SpinPause() { pause() }

  /// WFI: stop until an interrupt enabled in sie is pending. It resumes
  /// with sstatus.SIE clear too; the interrupt is then taken when SIE is set.
  @_semantics("tarwin.context.any")
  public func rv64WaitForInterrupt() { wfi() }

  /// `KernelInterruptMask` over sstatus.SIE. The token is the prior SIE bit.
  public struct Rv64InterruptEnableMask: KernelInterruptMask {
    @_semantics("tarwin.context.any")
    public init() {}

    @_semantics("tarwin.context.any")
    public func maskInterrupts() -> UInt64 { rv64MaskInterrupts() }

    @_semantics("tarwin.context.any")
    public func restoreInterrupts(_ token: UInt64) { rv64RestoreInterrupts(token) }
  }
#endif
