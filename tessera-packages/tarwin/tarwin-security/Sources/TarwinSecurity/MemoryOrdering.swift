import Builtin

/// A system-scope acquire fence for protected security records. The kernel
/// security module deliberately does not depend on KCore, whose public fence
/// has the same machine meaning; protected-record decoding is part of the
/// security boundary and must carry its ordering in the module that defines
/// it. This orders ordinary memory only, not device memory or TLB state.
@_semantics("tarwin.context.any")
@inline(__always)
func protectedMemoryFenceAcquire() {
  Builtin.fence_acquire()
}

/// A system-scope release fence for protected security-record publication.
/// Every data-word store before this fence must be visible to a reader that
/// acquires the defining-word store after it.
@_semantics("tarwin.context.any")
@inline(__always)
func protectedMemoryFenceRelease() {
  Builtin.fence_release()
}

/// A system-scope sequentially consistent fence for withdrawal edges. A
/// clearing first word must become visible before any erasure store after it;
/// otherwise a weakly ordered machine could present the record as live while
/// its authority words have already been erased.
@_semantics("tarwin.context.any")
@inline(__always)
func protectedMemoryFenceSeqCst() {
  Builtin.fence_seqcst()
}
