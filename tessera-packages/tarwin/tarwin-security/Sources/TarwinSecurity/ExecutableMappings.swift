/// Provenance evidence for a user executable mapping. The enum is policy
/// evidence supplied by the kernel component that already established it;
/// image bytes, a target process or a driver never choose this case.
public enum UserExecutableMappingSource: Equatable {
  /// The kernel loader authenticated the exact signed image and is installing
  /// its verified code pages.
  case kernelLoaderAuthenticatedImage
  /// The compile-service role sealed this exact memory object and its device
  /// signature is valid on this device.
  case compileServiceSealedObject
  /// Guest memory belonging to a virtual machine. It may be executable inside
  /// the guest, but is never executable by host user space.
  case hypervisorGuestMemory
  /// Anonymous, file-backed or otherwise ordinary memory with no code authority.
  case ordinaryMemory
}

/// Section 7.4's producer boundary for executable memory in user processes.
/// This is intentionally separate from the page-role invariant: even a page
/// whose role can represent code is not executable until one of the two
/// authorized code producers establishes that provenance. The hypervisor case
/// remains closed because guest RAM is never host-executable.
public func userExecutableMappingSourcePermitted(
  _ source: UserExecutableMappingSource, role: PageRole
) -> Bool {
  switch source {
  case .kernelLoaderAuthenticatedImage:
    return role == .signedImageCode
  case .compileServiceSealedObject:
    return role == .sealedCompileCode
  case .hypervisorGuestMemory, .ordinaryMemory:
    return false
  }
}

/// The complete user-executable mapping admission check owned by kernel
/// security: W^X and role invariants from the protected mapping rules plus
/// producer authority from section 7.4. It does not replace the compile
/// service's object sealing check or the target process's dynamic-TIR
/// entitlement check; those are separate policy inputs before this point.
public func userExecutableMappingAllowed(
  role: PageRole, wanted: MappingRights, source: UserExecutableMappingSource
) -> Bool {
  guard wanted.user, wanted.executable, !wanted.writable,
    mappingAllowed(role, wanted)
  else { return false }
  return userExecutableMappingSourcePermitted(source, role: role)
}
