import TarwinArchHostedMachine
import TarwinSyscall

// Tarwin.md section 10.3 on the hosted machine: the system-call layer's
// fault-recoverable user copies run against the hosted user address space,
// so the system-call tests exercise the same access checking, tag handling
// and page-granular bulk copies a kernel composes on hardware.
extension HostedUserCopy: @retroactive UserCopyPrimitive {}
