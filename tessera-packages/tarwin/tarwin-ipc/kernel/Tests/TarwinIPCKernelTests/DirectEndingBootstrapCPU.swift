import TarwinIPCChannels
import TarwinSched
import TarwinSchedKernel

// The host rig owns the direct operation's terminal result itself: the host
// thread blocked in the rig is the thread that resumes, and the rig carries
// `.timeout` or `.cancelled` to it. The portable bootstrap scheduler therefore
// only needs to consume the same receiver or donation token; it has no
// direct-operation record of its own to write. The conformance is test-local
// and lets the kernel IPC tests exercise the production exact-thread paths
// rather than substituting the active-call heap for the direct deadline
// ownership the machine boundary now uses.
extension BootstrapCPU: @retroactive DirectSwitchEndingCPU {
  public typealias End = KernelDirectEnd

  public mutating func withdraw(_ wait: Receiver, now: UInt64, end: End) -> Bool {
    withdraw(wait, now: now)
  }

  public mutating func revoke(_ loan: Donation, now: UInt64, end: End) -> Bool {
    revoke(loan, now: now)
  }
}

