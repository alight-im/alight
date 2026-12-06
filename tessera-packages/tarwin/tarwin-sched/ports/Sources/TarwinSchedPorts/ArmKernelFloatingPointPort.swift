#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
import TarwinArchAarch64

/// Production aarch64 bracket lane used by `KernelFloatingPointMachine`.
/// The lane itself is validated by `tarwin-arch-aarch64`; this adaptation
/// only fixes the scheduler composition contract that the per-CPU lane is
/// pinned, private and deep enough before the machine is composed.
extension ArmKernelFloatingPointLane: SchedulerKernelFloatingPointBracket {
  @_semantics("tarwin.context.any")
  public var kernelFloatingPointFrames: Int { frames }

  @_semantics("tarwin.context.any")
  public func enterKernelBracket(depth: Int) -> Bool {
    // Invariant: The composing kernel installed this lane on exactly one
    // CPU with pinned private frame memory, and the scheduler claimed this
    // zero-based nesting depth before the copy, so the architecture lane's
    // ownership precondition is the adapter's construction contract.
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
