import TarwinArchHosted

extension HostedAddressSpace {
  /// Resolve one hosted data-access fault through the file pager. The host
  /// exception evidence carried by the cross-platform boundary has no access
  /// direction bit, so protection evidence is interpreted in two stages. An
  /// absent file page is first populated as the shared clean cache copy. If
  /// the original access was a store it faults again immediately; a
  /// protection fault against a page already readable through the cache
  /// cannot have been a read, so that second fault is the exact copy-on-write
  /// upgrade edge. Instruction fetches are excluded here because their
  /// faulting address is the program counter rather than data access evidence.
  func resumeAfterFileFaultEvidence(
    kind: HostException.Kind, code: UInt64, faultAddress: UInt64, pc: UInt64,
    state: HostExceptionState, invalidAddress: UInt64, protectionFailure: UInt64
  ) throws -> HostExceptionDisposition? {
    guard kind == .badAccess,
      code == invalidAddress || code == protectionFailure,
      pc != faultAddress
    else { return nil }
    let first = try fault(address: faultAddress, access: .read)
    if first == .mapped { return .resume(state) }
    guard first == .notPresentOnHost,
      code == protectionFailure,
      try fault(address: faultAddress, access: .write) == .mapped
    else { return nil }
    return .resume(state)
  }
}
