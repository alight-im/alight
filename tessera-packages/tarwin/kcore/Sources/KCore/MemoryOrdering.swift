import Builtin

/// A system-scope acquire fence. Every memory access the compiler or the
/// processor would otherwise move before this fence stays after it, pairing
/// with a release publication or another release edge. This orders ordinary
/// memory only; device-memory acknowledgement and TLB maintenance keep their
/// architecture-specific barrier rules.
@_semantics("tarwin.context.any")
public func kernelMemoryFenceAcquire() {
  Builtin.fence_acquire()
}

/// A system-scope release fence. Memory accesses before this fence cannot be
/// reordered after it; when the publication after the fence is observed
/// through acquire ordering, they are visible to the observer. This is the
/// standalone publication half of an atomic state machine, not a two-way
/// fence for the accesses after it. Use an atomic release operation itself
/// where the publication is one atomic store or RMW.
@_semantics("tarwin.context.any")
public func kernelMemoryFenceRelease() {
  Builtin.fence_release()
}

/// A system-scope acquire-release fence. It orders memory access in both
/// directions without taking part in the total sequentially consistent order.
@_semantics("tarwin.context.any")
public func kernelMemoryFenceAcqRel() {
  Builtin.fence_acqrel()
}

/// A system-scope fence in the architecture's total sequentially consistent
/// order. Multiword lock-free state machines need this when independent
/// atomics have no one-way publication edge that can order them: the seqlock
/// validation load is the canonical example. It is not a data-cache clean,
/// an MMIO completion barrier or a TLB synchronization barrier.
@_semantics("tarwin.context.any")
public func kernelMemoryFenceSeqCst() {
  Builtin.fence_seqcst()
}
