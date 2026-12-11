#if os(Linux)
import TarwinArchHosted
import TarwinTaskTransport

extension HostedAddressSpace {
  public func resumeAfterFileFault(_ exception: HostException) throws -> HostExceptionDisposition? {
    try resumeAfterFileFaultEvidence(
      kind: exception.kind, code: exception.code, faultAddress: exception.faultAddress,
      pc: exception.pc, state: exception.state, invalidAddress: UInt64(KERN_INVALID_ADDRESS),
      protectionFailure: UInt64(KERN_PROTECTION_FAILURE))
  }
}
#endif
