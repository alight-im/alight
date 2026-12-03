import TarwinMM

/// How the kernel heap protects freed memory on this machine (Tarwin
/// section 14.3): tagged and checked synchronously where every processor has
/// memory tagging, held in a quarantine elsewhere. x64 and rv64 have no
/// memory tagging, so their heaps always take the quarantine.
@_semantics("tarwin.context.any")
public func kernelHeapTagPolicy(memoryTaggingOnEveryProcessor: Bool) -> HeapTagPolicy {
  memoryTaggingOnEveryProcessor ? .synchronousMTE : .noHardwareTags
}
