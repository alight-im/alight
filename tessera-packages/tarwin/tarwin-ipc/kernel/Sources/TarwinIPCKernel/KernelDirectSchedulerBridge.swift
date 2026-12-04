import TarwinIPCChannels
import TarwinSched
import TarwinSchedKernel

// The kernel scheduler's direct-operation CPU is the production
// implementation of the IPC boundary's direct switch (Tarwin §16.4): the
// operations and tokens have the same meanings, but tarwin-sched is a lower
// layer and cannot name this protocol. Stating the conformance here keeps a
// composing kernel from duplicating the scheduler's audited transition in
// adaptor code. The only witness that is not already spelled the same is
// the fused reply-and-wait: the scheduler's `replyAndWait` returns its own
// result type, which is converted case-for-case into the IPC boundary's.
extension KernelDirectCPU: @retroactive DirectSwitchCPU {
  /// Convert the production scheduler's fused reply-and-wait outcome into
  /// the IPC boundary's result. Every other requirement is witnessed by the
  /// operation of the same name on `KernelDirectCPU`.
  @_semantics("tarwin.context.any")
  public mutating func replyAndWaitResult(
    _ loan: Donation, now: UInt64, deliver: () -> Bool
  ) -> DirectSwitchReplyWait<Receiver> {
    kernelDirectReplyWait(replyAndWait(loan, now: now, deliver: deliver))
  }
}

/// The case-for-case conversion at the composition edge. It is separate
/// from the conformance so tests can exercise it without standing up a
/// processor; the operation producing `outcome` is tested with the
/// production scheduler.
func kernelDirectReplyWait(
  _ outcome: BootstrapCPU.ReplyWait
) -> DirectSwitchReplyWait<BootstrapCPU.Receiver> {
  switch outcome {
  case .failed:
    return .failed
  case .replied:
    return .replied
  case .parked(let receiver):
    return .parked(receiver)
  }
}
