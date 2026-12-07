/// The kinds of authority a caller may claim at the kernel boundary. Only a
/// resolved object handle can name authority in Tarwin; every other source is
/// ambient authority and is denied before the object check is even consulted.
public enum SandboxAuthoritySource: Equatable, Sendable {
  case handle
  case userIdentifier
  case groupIdentifier
  case superuser
  case globalFileNamespace
  case globalNetworkAccess
  case processIdentifier
  case sharedMutableKernelState
}

/// The object family a capability names. The object package owns type and
/// handle decoding; this family is the security-policy boundary after that
/// resolution, so a handle of the wrong object cannot satisfy an operation.
public enum SandboxObjectFamily: Equatable, Sendable {
  case node
  case networkEndpoint
  case process
  case job
  case memory
  case channel
  case service
  case device
  case resource
  case otherKernelObject
}

/// Evidence produced by handle resolution. `validObject` means the handle's
/// salt, generation, index, type and lifetime all resolved to a live object;
/// the rights words are the handle rights and that object's maximum rights.
public struct SandboxCapabilityEvidence: Equatable, Sendable {
  public let validObject: Bool
  public let family: SandboxObjectFamily
  public let rights: UInt64
  public let maximumRights: UInt64

  public init(
    validObject: Bool, family: SandboxObjectFamily, rights: UInt64,
    maximumRights: UInt64
  ) {
    self.validObject = validObject
    self.family = family
    self.rights = rights
    self.maximumRights = maximumRights
  }
}

public enum SandboxAccessVerdict: Equatable, Sendable {
  case permitted
  case ambientAuthorityDenied
  case missingCapability
  case capabilityRightsEscape
  case wrongObject
  case malformedRequest
  case insufficientRights
}

/// Section 25.1/25.9 access admission. A request is valid only when its
/// authority source is a handle, resolution produced a live object of exactly
/// the required family, the handle rights are contained in the object's
/// maximum rights, and every nonzero required right is present. No user ID,
/// group, superuser, path name, process number or global network claim can
/// substitute for that capability.
public func sandboxAccessVerdict(
  authoritySource: SandboxAuthoritySource,
  capability: SandboxCapabilityEvidence?,
  requiredFamily: SandboxObjectFamily,
  requiredRights: UInt64
) -> SandboxAccessVerdict {
  guard authoritySource == .handle else { return .ambientAuthorityDenied }
  guard requiredRights != 0 else { return .malformedRequest }
  guard let capability, capability.validObject else { return .missingCapability }
  guard (capability.rights & ~capability.maximumRights) == 0 else {
    return .capabilityRightsEscape
  }
  guard capability.family == requiredFamily else { return .wrongObject }
  guard (capability.rights & requiredRights) == requiredRights else {
    return .insufficientRights
  }
  return .permitted
}

public func sandboxAccessPermitted(
  authoritySource: SandboxAuthoritySource,
  capability: SandboxCapabilityEvidence?,
  requiredFamily: SandboxObjectFamily,
  requiredRights: UInt64
) -> Bool {
  sandboxAccessVerdict(
    authoritySource: authoritySource, capability: capability,
    requiredFamily: requiredFamily, requiredRights: requiredRights) == .permitted
}

/// Endpoint creation classes governed by section 25.4. The mapping is exact:
/// one kind does not imply another network entitlement.
public enum NetworkEndpointCreation: Equatable, Sendable {
  case client
  case server
  case local
  case vpn
  /// Raw and ICMP endpoints (`tessera.network.raw`, system images only).
  case raw
}

public func networkEndpointEntitlement(
  _ creation: NetworkEndpointCreation
) -> KernelEntitlement {
  switch creation {
  case .client: return .networkClient
  case .server: return .networkServer
  case .local: return .networkLocal
  case .vpn: return .networkVPN
  case .raw: return .networkRaw
  }
}

/// There is no global network access in the sandbox. Endpoint creation is
/// admitted only through the process's effective signed entitlement mask (the
/// signed image intersected with its job ceiling).
public func networkEndpointCreationPermitted(
  _ creation: NetworkEndpointCreation, signedMask: UInt64, jobCeiling: UInt64
) -> Bool {
  entitlementGranted(
    networkEndpointEntitlement(creation), signedMask: signedMask,
    jobCeiling: jobCeiling)
}

public enum SecurityServiceOperation: Equatable, Sendable {
  /// Lifecycle custody of key objects: creation, wrapping, locking and
  /// destruction rather than a cryptographic result.
  case keyManagement
  /// Cryptographic use of an already live key object. The result may leave
  /// the kernel; the key bytes never do.
  case cryptographicUse
  case attestationQuote
  case sealedStorage
}

public enum SecurityOperationCaller: Equatable, Sendable {
  case securityService
  case otherSystemService
  case application
}

public enum SecurityOperationAdmission: Equatable, Sendable {
  case admitted
  case applicationCaller
  case missingSecurityResource
  case wrongService
}

/// Admit one direct kernel security operation. `securityResourceAuthorized`
/// is the object layer's evidence that the presented handle is the boot-time
/// singleton Security resource. Applications are denied even if a transfer
/// bug lets such a handle reach one; the service boundary is a second,
/// independent check. Applications still receive attestation indirectly
/// through LibTessera and the security service, never through this operation.
public func admitSecurityOperation(
  _ operation: SecurityServiceOperation,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller
) -> SecurityOperationAdmission {
  switch operation {
  case .keyManagement, .cryptographicUse, .attestationQuote, .sealedStorage:
    break
  }
  guard caller != .application else { return .applicationCaller }
  guard securityResourceAuthorized else { return .missingSecurityResource }
  guard caller == .securityService else { return .wrongService }
  return .admitted
}
