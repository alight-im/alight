import KCore

/// The maskable-interrupt flag of RFLAGS and the two instructions an idle or
/// spinning CPU executes (Tarwin sections 8.6 and 18).
#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_cli") private func cli()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_rflags") private func readRFLAGS() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_write_rflags_if") private func writeRFLAGS(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_pause") private func pause()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_hlt") private func hlt()

  /// RFLAGS.IF, the only bit of an interrupt-mask token that is restored.
  public let x64InterruptFlag: UInt64 = 1 << 9

  /// Turn maskable interrupts off on this CPU and return RFLAGS as it was.
  @_semantics("tarwin.context.any")
  public func x64MaskInterrupts() -> UInt64 {
    let flags = readRFLAGS()
    cli()
    return flags
  }

  /// Put RFLAGS.IF back to what `token`, a value `x64MaskInterrupts`
  /// returned on this CPU, holds. No other flag of the caller changes.
  @_semantics("tarwin.context.any")
  public func x64RestoreInterrupts(_ token: UInt64) {
    let flags = readRFLAGS()
    writeRFLAGS(flags & ~x64InterruptFlag | token & x64InterruptFlag)
  }

  /// Turn maskable interrupts on. Only code that knows no outer critical
  /// section exists may call it: the first code of a thread, or the idle loop.
  @_semantics("tarwin.context.any")
  public func x64UnmaskInterrupts() {
    writeRFLAGS(readRFLAGS() | x64InterruptFlag)
  }

  /// Whether maskable interrupts are on for the caller.
  @_semantics("tarwin.context.any")
  public func x64InterruptsUnmasked() -> Bool { readRFLAGS() & x64InterruptFlag != 0 }

  /// PAUSE: the body of a spin-wait.
  @_semantics("tarwin.context.any")
  public func x64SpinPause() { pause() }

  /// HLT: stop until the next interrupt. With interrupts off only an NMI,
  /// SMI, INIT or reset ends it.
  @_semantics("tarwin.context.any")
  public func x64WaitForInterrupt() { hlt() }

  /// `KernelInterruptMask` over RFLAGS.IF. The token is the complete prior
  /// RFLAGS; a nested mask restores to masked, never to unmasked.
  public struct X64InterruptFlagMask: KernelInterruptMask {
    @_semantics("tarwin.context.any")
    public init() {}

    @_semantics("tarwin.context.any")
    public func maskInterrupts() -> UInt64 { x64MaskInterrupts() }

    @_semantics("tarwin.context.any")
    public func restoreInterrupts(_ token: UInt64) { x64RestoreInterrupts(token) }
  }
#endif
