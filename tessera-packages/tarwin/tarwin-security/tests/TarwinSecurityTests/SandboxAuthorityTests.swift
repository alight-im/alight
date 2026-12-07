import XCTest

@testable import TarwinSecurity

final class SandboxAuthorityTests: XCTestCase {
  private func capability(
    family: SandboxObjectFamily = .networkEndpoint, rights: UInt64 = 0b110,
    maximumRights: UInt64 = 0b110
  ) -> SandboxCapabilityEvidence {
    SandboxCapabilityEvidence(
      validObject: true, family: family, rights: rights, maximumRights: maximumRights)
  }

  func testOnlyHandleAuthorityCanSatisfyAccess() {
    let cap = capability()
    XCTAssertEqual(
      sandboxAccessVerdict(
        authoritySource: .handle, capability: cap, requiredFamily: .networkEndpoint,
        requiredRights: 0b010),
      .permitted)
    XCTAssertTrue(
      sandboxAccessPermitted(
        authoritySource: .handle, capability: cap, requiredFamily: .networkEndpoint,
        requiredRights: 0b100))

    for source in [
      SandboxAuthoritySource.userIdentifier, .groupIdentifier, .superuser,
      .globalFileNamespace, .globalNetworkAccess, .processIdentifier,
      .sharedMutableKernelState,
    ] {
      XCTAssertEqual(
        sandboxAccessVerdict(
          authoritySource: source, capability: cap, requiredFamily: .networkEndpoint,
          requiredRights: 0b010),
        .ambientAuthorityDenied, "\(source)")
    }
  }

  func testCapabilityMustBeLiveExactAndWithinMaximumRights() {
    XCTAssertEqual(
      sandboxAccessVerdict(
        authoritySource: .handle, capability: nil, requiredFamily: .networkEndpoint,
        requiredRights: 1),
      .missingCapability)
    XCTAssertEqual(
      sandboxAccessVerdict(
        authoritySource: .handle,
        capability: SandboxCapabilityEvidence(
          validObject: false, family: .networkEndpoint, rights: 1, maximumRights: 1),
        requiredFamily: .networkEndpoint, requiredRights: 1),
      .missingCapability)
    XCTAssertEqual(
      sandboxAccessVerdict(
        authoritySource: .handle, capability: capability(family: .process),
        requiredFamily: .networkEndpoint, requiredRights: 0b010),
      .wrongObject)
    XCTAssertEqual(
      sandboxAccessVerdict(
        authoritySource: .handle,
        capability: capability(rights: 0b111, maximumRights: 0b110),
        requiredFamily: .networkEndpoint, requiredRights: 0b001),
      .capabilityRightsEscape)
    XCTAssertEqual(
      sandboxAccessVerdict(
        authoritySource: .handle, capability: capability(), requiredFamily: .networkEndpoint,
        requiredRights: 0),
      .malformedRequest)
    XCTAssertEqual(
      sandboxAccessVerdict(
        authoritySource: .handle, capability: capability(), requiredFamily: .networkEndpoint,
        requiredRights: 0b001),
      .insufficientRights)
  }

  func testNetworkEndpointEntitlementsAreExactAndJobBounded() {
    XCTAssertEqual(networkEndpointEntitlement(.client), .networkClient)
    XCTAssertEqual(networkEndpointEntitlement(.server), .networkServer)
    XCTAssertEqual(networkEndpointEntitlement(.local), .networkLocal)
    XCTAssertEqual(networkEndpointEntitlement(.vpn), .networkVPN)

    let client = UInt64(1) << KernelEntitlement.networkClient.rawValue
    let server = UInt64(1) << KernelEntitlement.networkServer.rawValue
    let local = UInt64(1) << KernelEntitlement.networkLocal.rawValue
    let vpn = UInt64(1) << KernelEntitlement.networkVPN.rawValue
    let all = client | server | local | vpn

    XCTAssertTrue(networkEndpointCreationPermitted(.client, signedMask: all, jobCeiling: all))
    XCTAssertTrue(networkEndpointCreationPermitted(.server, signedMask: server, jobCeiling: all))
    XCTAssertTrue(networkEndpointCreationPermitted(.local, signedMask: local, jobCeiling: all))
    XCTAssertTrue(networkEndpointCreationPermitted(.vpn, signedMask: vpn, jobCeiling: all))
    XCTAssertFalse(networkEndpointCreationPermitted(.client, signedMask: server, jobCeiling: all))
    XCTAssertFalse(networkEndpointCreationPermitted(.server, signedMask: client, jobCeiling: all))
    XCTAssertFalse(networkEndpointCreationPermitted(.vpn, signedMask: all, jobCeiling: all & ~vpn))
  }

  func testSecurityOperationsRequireSecurityResourceAndSecurityService() {
    for operation in [
      SecurityServiceOperation.keyManagement, .cryptographicUse, .attestationQuote, .sealedStorage,
    ] {
      XCTAssertEqual(
        admitSecurityOperation(
          operation, securityResourceAuthorized: true, caller: .securityService),
        .admitted)
      XCTAssertEqual(
        admitSecurityOperation(
          operation, securityResourceAuthorized: false, caller: .securityService),
        .missingSecurityResource)
      XCTAssertEqual(
        admitSecurityOperation(
          operation, securityResourceAuthorized: true, caller: .otherSystemService),
        .wrongService)
      XCTAssertEqual(
        admitSecurityOperation(
          operation, securityResourceAuthorized: true, caller: .application),
        .applicationCaller)
      // The application refusal does not depend on whether the object-layer
      // evidence is also missing: a resource can never become application authority.
      XCTAssertEqual(
        admitSecurityOperation(
          operation, securityResourceAuthorized: false, caller: .application),
        .applicationCaller)
    }
  }
}
