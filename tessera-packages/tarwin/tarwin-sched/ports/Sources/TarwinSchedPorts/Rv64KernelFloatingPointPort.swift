#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
import TarwinArchRv64

/// Production rv64 bracket lane used by `KernelFloatingPointMachine`.
/// rv64 floating-point and vector state is eager thread state, while the
/// kernel bracket still needs per-hart nesting frames so kernel vector
/// execution cannot leak into the interrupted thread. This adaptation is
/// the scheduler port's half of that boundary.
extension Rv64KernelFloatingPointLane: SchedulerKernelFloatingPointBracket {
  @_semantics("tarwin.context.any")
  public var kernelFloatingPointFrames: Int { frames }

  @_semantics("tarwin.context.any")
  public func enterKernelBracket(depth: Int) -> Bool {
    // Invariant: The composing kernel installed this lane on exactly one
    // hart with pinned private frame memory sized for that hart's `vlenb`,
    // and the scheduler claimed this zero-based nesting depth before the
    // copy.
    unsafe enter(depth: depth)
  }

  @_semantics("tarwin.context.any")
  public func leaveKernelBracket(depth: Int) -> Bool {
    // Invariant: As at entry; the scheduler exits brackets in strict LIFO
    // order on the same hart and keeps the frame claimed until this copy
    // returns.
    unsafe leave(depth: depth)
  }
}
#endif
