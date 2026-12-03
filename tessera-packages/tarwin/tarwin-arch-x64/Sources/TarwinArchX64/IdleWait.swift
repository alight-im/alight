/// Idle on an x64 CPU that MONITOR and MWAIT do not serve (Tarwin sections
/// 12.7 and 26.1; decision AX-056): the halt every CPU has, and the ACPI
/// processor states a platform enters by reading a system I/O port.
///
/// Neither watches a wake word. Whoever makes work for a CPU that idles
/// this way sends it an interrupt (`x64SendKernelIPI`); a store alone wakes
/// only a CPU waiting in `x64MonitorWait`.

/// An ACPI processor idle state entered by a byte read of a system I/O
/// port: a `_CST` entry whose register is in SystemIO space, or the FADT's
/// P_LVL2 and P_LVL3 (the processor block's bytes 4 and 5).
public struct X64PortIdleState: Equatable, Sendable {
  /// The port whose read enters the state.
  public let port: UInt16
  /// A port whose 32-bit read has no effect, read after `port` to give the
  /// chipset time to stop the CPU: the ACPI power-management timer where
  /// the FADT places it in I/O space. Nil on a platform that has none; the
  /// state is entered all the same and the CPU may run a few instructions
  /// of its idle loop before it stops.
  public let settlePort: UInt16?

  /// Nil for port 0 (ACPI's "no such register"), for a settle port that is
  /// the state's own port, and for a settle port whose four bytes run past
  /// the last port. A settle port of 0 is none.
  @_semantics("tarwin.context.any")
  public init?(port: UInt16, settlePort: UInt16? = nil) {
    guard port != 0 else { return nil }
    if let settlePort, settlePort != 0 {
      // The settle read is four bytes wide: it must not touch the state's
      // port either.
      guard x64PortAccessValid(settlePort, width: 4),
        port < settlePort || UInt32(port) >= UInt32(settlePort) + 4
      else { return nil }
      self.settlePort = settlePort
    } else {
      self.settlePort = nil
    }
    self.port = port
  }
}

/// How an idle wait without a wake word ended.
public enum X64IdleWaitOutcome: Equatable, Sendable {
  /// Nothing was executed: the caller did not have interrupts masked.
  case refused
  /// The CPU stopped, or found an interrupt already pending, and runs
  /// again. A wait may end for no reason the caller can see, so the caller
  /// looks at its own conditions again.
  case woke
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_halt_wait") private func haltWait(_ flags: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_port_wait")
  private func portWait(_ port: UInt64, _ flags: UInt64, _ settle: UInt64) -> UInt64

  /// Halt until the next interrupt and take it: C1 on a CPU without MONITOR
  /// and MWAIT.
  ///
  /// The caller has interrupts masked and has decided there is nothing to
  /// run. Interrupts are unmasked and the CPU halted in one step, so an
  /// interrupt that was pending, or that arrives at any point after the
  /// caller's decision, ends the halt; its handler runs inside the call and
  /// the caller gets interrupts back masked. `clearBuffers` overwrites the
  /// CPU's buffers before the halt (section 25.8, same-core siblings).
  /// Every register is retained and the local APIC timer keeps running.
  @_semantics("tarwin.context.any")
  public func x64HaltWait(clearBuffers: Bool = false) -> X64IdleWaitOutcome {
    guard !x64InterruptsUnmasked() else { return .refused }
    _ = haltWait(clearBuffers ? 2 : 0)
    return .woke
  }

  /// Enter the ACPI idle state `state` and return when an interrupt is
  /// pending.
  ///
  /// The caller has interrupts masked and keeps them masked: the interrupt
  /// that ends the state stays pending and is taken where the caller
  /// unmasks, so the idle loop looks at its conditions before any handler
  /// runs. An interrupt pending on entry ends the state at once. Every
  /// register is retained; whether the local APIC timer and the time-stamp
  /// counter keep running is `X64IdleRetention`'s answer for a state deeper
  /// than C1, which every state entered this way is. What a C3 state asks
  /// of the caller beyond the read (bus-master arbitration, or flushing
  /// caches where the FADT says the platform does not keep them coherent)
  /// is the caller's to do around this call.
  @_semantics("tarwin.context.any")
  public func x64PortWait(_ state: X64PortIdleState, clearBuffers: Bool = false)
    -> X64IdleWaitOutcome
  {
    guard !x64InterruptsUnmasked() else { return .refused }
    var flags: UInt64 = clearBuffers ? 2 : 0
    if state.settlePort != nil { flags |= 4 }
    _ = portWait(UInt64(state.port), flags, UInt64(state.settlePort ?? 0))
    return .woke
  }
#endif
