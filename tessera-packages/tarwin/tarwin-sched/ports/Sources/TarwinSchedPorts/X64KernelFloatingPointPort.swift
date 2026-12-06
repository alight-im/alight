#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
import TarwinArchX64

/// Production x64 bracket lane used by `KernelFloatingPointMachine`. The
/// lane's XSAVE state and frame geometry are validated by
/// `tarwin-arch-x64`; this adaptation supplies the scheduler-facing port
/// contract without moving register policy into TarwinSched.
extension X64KernelFloatingPointLane: SchedulerKernelFloatingPointBracket {
  @_semantics("tarwin.context.any")
  public var kernelFloatingPointFrames: Int { frames }

  @_semantics("tarwin.context.any")
  public func enterKernelBracket(depth: Int) -> Bool {
    // Invariant: The composing kernel installed this lane on exactly one
    // CPU with pinned private XSAVE frame memory whose layout came from
    // the machine's final XCR0, and the scheduler claimed this zero-based
    // nesting depth before the copy.
    unsafe enter(depth: depth)
  }

  @_semantics("tarwin.context.any")
  public func leaveKernelBracket(depth: Int) -> Bool {
    // Invariant: As at entry; the scheduler exits brackets in strict LIFO
    // order on the same CPU and keeps the frame claimed until this copy
    // returns.
    unsafe leave(depth: depth)
  }
}
#endif
