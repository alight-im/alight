import TarwinSched

// The production scheduler already implements the exact token and transition
// semantics of the IPC boundary. Keeping the conformances at this composition
// edge prevents TarwinSched (a lower layer) from depending on IPC while making
// the linked kernel use the audited implementation rather than a parallel one.
extension BootstrapCPU.Receiver: DirectSwitchReceiver {}
extension BootstrapCPU.Donation: DirectSwitchDonation {}
extension BootstrapCPU: DirectSwitchCPU {}
