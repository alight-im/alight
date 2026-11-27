import GuestSuite
import TarwinSecurity

// On-target cases of the §34.1 Security suite (§25). These first cases run
// the kernel's architecture-independent admission predicates on the machine;
// they do not emulate a user process or claim evidence of the page tables,
// which the hardware probes exercise separately.

/// Runs one security case between two readings of the heap and prefixes its
/// raw observations with the strict security health capture.
private func measuredSecurityBehavior(
  _ context: inout CaseContext, behavior: StaticString,
  _ body: (inout Observations) -> Bool
) {
  let heap = HeapMark()
  var checks = Observations()
  let completed = body(&checks)
  let restored = heap.restored
  context.capture.text("tarwin-security-health\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  let outcome: StaticString
  if completed {
    outcome = checks.failureCount == 0 ? "completed-passed" : "completed-failed"
  } else {
    outcome = checks.failureCount == 0 ? "incomplete" : "failed-incomplete"
  }
  context.capture.text("security-behavior")
  context.capture.byte(9)
  context.capture.text(behavior)
  context.capture.byte(9)
  context.capture.text(outcome)
  context.capture.byte(10)
  context.capture.text("end\ttarwin-security-health\n")
  checks.report(&context)
  context.expect(restored, "the heap returned to its starting state")
}

// MARK: security.capability-only

private func capabilityOnly(_ checks: inout Observations) -> Bool {
  let node = SandboxCapabilityEvidence(
    validObject: true, family: .node, rights: 0b0111, maximumRights: 0b0111)
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .handle, capability: node,
      requiredFamily: .node, requiredRights: 0b0011) == .permitted,
    "a live handle of the required object with the required rights is admitted")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .userIdentifier, capability: node,
      requiredFamily: .node, requiredRights: 0b0011) == .ambientAuthorityDenied,
    "a user identifier is not authority")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .groupIdentifier, capability: node,
      requiredFamily: .node, requiredRights: 0b0011) == .ambientAuthorityDenied,
    "a group identifier is not authority")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .superuser, capability: node,
      requiredFamily: .node, requiredRights: 0b0011) == .ambientAuthorityDenied,
    "superuser is not authority")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .globalFileNamespace, capability: node,
      requiredFamily: .node, requiredRights: 0b0011) == .ambientAuthorityDenied,
    "a global file namespace is not authority")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .globalNetworkAccess, capability: node,
      requiredFamily: .node, requiredRights: 0b0011) == .ambientAuthorityDenied,
    "global network access is not authority")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .processIdentifier, capability: node,
      requiredFamily: .node, requiredRights: 0b0011) == .ambientAuthorityDenied,
    "a process identifier is not authority")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .sharedMutableKernelState, capability: node,
      requiredFamily: .node, requiredRights: 0b0011) == .ambientAuthorityDenied,
    "shared mutable kernel state is not authority")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .handle, capability: node,
      requiredFamily: .node, requiredRights: 0) == .malformedRequest,
    "a request naming no right is malformed")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .handle, capability: nil,
      requiredFamily: .node, requiredRights: 0b0011) == .missingCapability,
    "a request without a capability is refused")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .handle,
      capability: SandboxCapabilityEvidence(
        validObject: false, family: .node, rights: 0b0111, maximumRights: 0b0111),
      requiredFamily: .node, requiredRights: 0b0011) == .missingCapability,
    "a handle that did not resolve to a live object is refused")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .handle,
      capability: SandboxCapabilityEvidence(
        validObject: true, family: .node, rights: 0b1111, maximumRights: 0b0111),
      requiredFamily: .node, requiredRights: 0b0011) == .capabilityRightsEscape,
    "handle rights outside the object's maximum rights are refused")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .handle, capability: node,
      requiredFamily: .memory, requiredRights: 0b0011) == .wrongObject,
    "a capability of the wrong object family is refused")
  checks.expect(
    sandboxAccessVerdict(
      authoritySource: .handle,
      capability: SandboxCapabilityEvidence(
        validObject: true, family: .node, rights: 0b0001, maximumRights: 0b0111),
      requiredFamily: .node, requiredRights: 0b0011) == .insufficientRights,
    "a capability missing one required right is refused")
  return true
}

func securityCases() -> [GuestCase] {
  [
    GuestCase("security.capability-only") { context in
      measuredSecurityBehavior(&context, behavior: "capability-only") { checks in
        capabilityOnly(&checks)
      }
    }
  ]
}
