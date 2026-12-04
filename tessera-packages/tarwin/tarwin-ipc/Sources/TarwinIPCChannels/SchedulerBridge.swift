import TarwinSched

// The production scheduler already implements the exact token and transition
// semantics of the IPC boundary. Keeping the conformances at this composition
// edge prevents TarwinSched (a lower layer) from depending on IPC while making
// the linked kernel use the audited implementation rather than a parallel one.
extension BootstrapCPU.Receiver: DirectSwitchReceiver {}
extension BootstrapCPU.Donation: DirectSwitchDonation {}

extension BootstrapCPU: DirectSwitchCPU {
  /// Convert the scheduler's native fused reply-and-wait outcome into the
  /// IPC boundary's result. `BootstrapCPU.replyAndWait` cannot itself be the
  /// witness: it correctly returns the scheduler's own `ReplyWait`, and
  /// TarwinSched must not depend on this package.
  public mutating func replyAndWaitResult(
    _ loan: Donation, now: UInt64, deliver: () -> Bool
  ) -> DirectSwitchReplyWait<Receiver> {
    switch replyAndWait(loan, now: now, deliver: deliver) {
    case .failed:
      return .failed
    case .replied:
      return .replied
    case .parked(let receiver):
      return .parked(receiver)
    }
  }
}
