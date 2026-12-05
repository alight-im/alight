import TarwinArchHostedMachine
import TarwinSecurity

// Exploit-mitigation acceptance cases over the hosted machine. The policy
// half is tarwin-security's production hardening requirement and boot
// admission decision; the attack half is executed against the hosted CPU's
// branch-target, shadow-stack and pointer-authentication mechanisms rather
// than restated as flags. The exact catalog keys remain hosted development
// evidence because the emitted index names `tarwin-hosted`.

private func controlFlowX64Features() -> CpuFeatures {
  x64AdmissionFeatures().union(.vmxEptUnrestrictedPosted)
}

/// Proves the production policy around one mandatory mitigation on a complete
/// CPU population: required on every CPU, boot refused when one CPU lacks it,
/// and unavailable as a per-process exception.
private func hardeningPolicyHolds(
  architecture: CpuArchitecture, features: CpuFeatures, mechanism: KernelHardening,
  mechanismObservation: String, checks: inout HostedSecurityChecks
) -> Bool {
  guard let required = requiredKernelHardening(architecture, features: features) else {
    checks.expect(false, "a complete CPU feature set has a hardening requirement")
    return false
  }
  checks.expect(required.contains(mechanism), mechanismObservation)

  let complete = [
    CpuHardeningState(features: features, active: required),
    CpuHardeningState(features: features, active: required),
  ]
  checks.expect(
    complete.withUnsafeBufferPointer { bootHardeningComplete(architecture, cpus: $0) },
    "a CPU population with every required mitigation active is admitted to run user code")

  var missing = required
  missing.remove(mechanism)
  let firstMissing = [
    CpuHardeningState(features: features, active: missing),
    CpuHardeningState(features: features, active: required),
  ]
  let secondMissing = [
    CpuHardeningState(features: features, active: required),
    CpuHardeningState(features: features, active: missing),
  ]
  checks.expect(
    firstMissing.withUnsafeBufferPointer { !bootHardeningComplete(architecture, cpus: $0) }
      && secondMissing.withUnsafeBufferPointer { !bootHardeningComplete(architecture, cpus: $0) },
    "one CPU missing the mitigation refuses the whole SMP boot")
  checks.expect(
    !processHardeningExceptionPermitted(),
    "no process attribute or image flag can disable the mitigation")
  return true
}

/// Indirect-control-flow enforcement: a branch is open only before the CPU
/// enables the mitigation; afterwards it must land on an architectural pad in
/// kernel-declared code. A pad byte pattern outside declared code is not a
/// target, and withdrawal of the declaration closes its pads again.
private func indirectControlFlowProof(
  _ machine: HostedMachine, _ checks: inout HostedSecurityChecks
) -> Bool {
  guard
    hardeningPolicyHolds(
      architecture: .x64, features: controlFlowX64Features(),
      mechanism: .forwardEdgeIntegrity,
      mechanismObservation: "forward-edge integrity is mandatory on a complete x64 CPU",
      checks: &checks)
  else { return false }

  let code = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 16)
  let data = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 16)
  defer {
    code.deallocate()
    data.deallocate()
  }
  code.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  data.initializeMemory(as: UInt8.self, repeating: 0, count: 16)
  HostedBranchTarget.write(to: code + 16)
  HostedBranchTarget.write(to: code + 60)
  HostedBranchTarget.write(to: data)
  let base = UInt64(UInt(bitPattern: code))
  let dataAddress = UInt64(UInt(bitPattern: data))
  let codeBuffer = UnsafeRawBufferPointer(start: code, count: 64)
  guard machine.declareKernelCode(codeBuffer) else {
    checks.expect(false, "the kernel declares its indirect-branch code range")
    return false
  }
  var declared = true
  defer {
    if declared { _ = machine.removeKernelCode(codeBuffer) }
  }

  checks.expect(
    machine.kernelIndirectBranch(to: base + 32) == nil
      && machine.untrackedKernelBranchCount == 1,
    "an indirect branch is open only while the hardware mitigation is off")
  checks.expect(
    machine.setExecutionControls(.branchTargets),
    "the hosted CPU enables indirect-branch landing enforcement")
  checks.expect(
    machine.kernelIndirectBranch(to: base + 16) == nil
      && machine.kernelIndirectBranch(to: base + 60) == nil,
    "an indirect branch reaches each architectural landing pad")
  checks.expect(
    machine.kernelIndirectBranch(to: base + 32) == .branchTarget(address: base + 32),
    "an indirect branch into the middle of a function is refused")
  checks.expect(
    machine.kernelIndirectBranch(to: dataAddress)
      == .access(address: dataAddress, access: .execute),
    "a landing-pad byte pattern outside kernel code is not executable")
  checks.expect(
    machine.untrackedKernelBranchCount == 1,
    "enforcement never counts a refused branch as an untracked open branch")

  checks.expect(
    machine.removeKernelCode(codeBuffer),
    "the kernel-code declaration withdraws exactly")
  declared = false
  checks.expect(
    machine.kernelIndirectBranch(to: base + 16)
      == .access(address: base + 16, access: .execute),
    "a withdrawn code range closes even at its former landing pad")
  return true
}

/// Backward-control-flow enforcement: calls and returns are a strict stack,
/// a mismatch is not consumed, underflow is a memory fault and the same
/// violation is a user fault or a kernel panic by origin.
private func backwardControlFlowProof(
  _ machine: HostedMachine, _ checks: inout HostedSecurityChecks
) -> Bool {
  guard
    hardeningPolicyHolds(
      architecture: .x64, features: controlFlowX64Features(),
      mechanism: .backwardEdgeIntegrity,
      mechanismObservation: "backward-edge integrity is mandatory on a complete x64 CPU",
      checks: &checks)
  else { return false }
  guard let stack = HostedShadowStack() else {
    checks.expect(false, "a kernel shadow stack is allocated with its guard pages")
    return false
  }
  checks.expect(
    machine.selectShadowStack(stack),
    "the running kernel context selects exactly one shadow stack")
  checks.expect(
    machine.shadowReturn(to: 0x1000)
      == .access(address: UInt64(stack.top), access: .read),
    "a return below the first call is a guard-page read fault")

  checks.expect(machine.shadowCall(0x1000) == nil, "the outer call records its return")
  checks.expect(machine.shadowCall(0x2000) == nil, "the nested call records its return")
  checks.expect(
    machine.shadowReturn(to: 0xbad) == .mismatch(expected: 0x2000, found: 0xbad)
      && stack.depth == 2,
    "a substituted return is refused without consuming the expected frame")
  checks.expect(
    machine.shadowReturn(to: 0x2000) == nil && stack.depth == 1,
    "the exact nested return is admitted once")
  checks.expect(
    machine.shadowReturn(to: 0x2000) == .mismatch(expected: 0x1000, found: 0x2000)
      && stack.depth == 1,
    "replaying the nested return is refused against the outer frame")
  checks.expect(
    machine.shadowReturn(to: 0x1000) == nil && stack.depth == 0,
    "the exact outer return empties the stack")

  let fault = HostedShadowStackFault.mismatch(expected: 1, found: 2)
  var user = HostedTrapFrame(origin: .user)
  checks.expect(
    machine.takeShadowStackFault(fault, frame: &user) == .userFault(.shadowStack),
    "a user shadow-stack violation is delivered as that user fault")
  var kernel = HostedTrapFrame(origin: .kernel)
  checks.expect(
    machine.takeShadowStackFault(fault, frame: &kernel) == .kernelPanic,
    "a kernel shadow-stack violation is a kernel panic")
  checks.expect(
    machine.selectShadowStack(nil),
    "the kernel context releases its shadow stack exactly once")
  return true
}

/// Code-pointer integrity: the production aarch64 hardening decision makes
/// kernel-key pointer authentication mandatory, and the hosted signing
/// mechanism binds the exact pointer, modifier, key and signature bits.
private func codePointerIntegrityProof(
  _ machine: HostedMachine, _ checks: inout HostedSecurityChecks
) -> Bool {
  guard
    hardeningPolicyHolds(
      architecture: .aarch64, features: aarch64AdmissionFeatures(),
      mechanism: .codePointerAuthentication,
      mechanismObservation: "code-pointer authentication is mandatory on a complete aarch64 CPU",
      checks: &checks)
  else { return false }
  checks.expect(
    machine.setExecutionControls(.pointerSigning),
    "the hosted CPU enables pointer signing")

  var keys = HostedPointerKeys()
  keys.instructionA = HostedPointerKeyValue(low: 0x1111, high: 0x2222)
  keys.instructionB = HostedPointerKeyValue(low: 0x3333, high: 0x4444)
  keys[.dataA] = HostedPointerKeyValue(low: 0x5555, high: 0x6666)
  checks.expect(
    machine.installPointerKeys(keys),
    "the kernel installs the CPU's pointer-signing keys")

  let pointer: UInt64 = 0x7fff_1234_5678
  let slot: UInt64 = 0xffff_8000_0000_1000
  guard let signed = machine.signPointer(pointer, modifier: slot, key: .instructionA),
    let otherSlotSigned = machine.signPointer(pointer, modifier: slot + 8, key: .instructionA)
  else {
    checks.expect(false, "an in-range kernel code pointer signs under instruction key A")
    return false
  }
  checks.expect(
    signed != pointer && HostedSignedPointer.strip(signed) == pointer,
    "signing changes only the authentication bits and stripping recovers the pointer")
  checks.expect(
    otherSlotSigned != signed,
    "the slot diversifier changes the signature of the same pointer")
  checks.expect(
    machine.authenticatePointer(signed, modifier: slot, key: .instructionA) == .success(pointer),
    "the exact pointer, key and modifier authenticate")
  checks.expect(
    machine.authenticatePointer(signed, modifier: slot + 8, key: .instructionA)
      == .failure(.authentication(pointer: signed)),
    "the same signature under another slot is a substitution fault")
  checks.expect(
    machine.authenticatePointer(signed, modifier: slot, key: .instructionB)
      == .failure(.authentication(pointer: signed)),
    "the same signature under another instruction key is a substitution fault")
  checks.expect(
    machine.authenticatePointer(signed, modifier: slot, key: .dataA)
      == .failure(.authentication(pointer: signed)),
    "an instruction signature does not authenticate as data")
  checks.expect(
    machine.authenticatePointer(pointer, modifier: slot, key: .instructionA)
      == .failure(.authentication(pointer: pointer)),
    "an unsigned substituted pointer is refused")
  let tampered = signed ^ (UInt64(1) << 63)
  checks.expect(
    machine.authenticatePointer(tampered, modifier: slot, key: .instructionA)
      == .failure(.authentication(pointer: tampered)),
    "one flipped authentication bit is a substitution fault")
  return true
}

@Sendable private func indirectControlFlowAcceptance(
  _ machine: HostedMachine, _ checks: inout HostedSecurityChecks
) -> Bool {
  indirectControlFlowProof(machine, &checks)
}

@Sendable private func returnControlFlowAcceptance(
  _ machine: HostedMachine, _ checks: inout HostedSecurityChecks
) -> Bool {
  backwardControlFlowProof(machine, &checks)
}

@Sendable private func codePointerIntegrityAcceptance(
  _ machine: HostedMachine, _ checks: inout HostedSecurityChecks
) -> Bool {
  codePointerIntegrityProof(machine, &checks)
}

@Sendable private func controlFlowAcceptance(
  _ machine: HostedMachine, _ checks: inout HostedSecurityChecks
) -> Bool {
  let indirect = indirectControlFlowProof(machine, &checks)
  let backward = backwardControlFlowProof(machine, &checks)
  return indirect && backward
}

@Sendable private func shadowStackAcceptance(
  _ machine: HostedMachine, _ checks: inout HostedSecurityChecks
) -> Bool {
  backwardControlFlowProof(machine, &checks)
}

/// The implemented control-flow acceptance cases, in catalog order.
func controlFlowAcceptanceCases() -> [HostedCase] {
  [
    hostedAcceptanceSecurityMachineCase(
      key: "security.control-flow", behavior: "return-oriented-and-jump-oriented-attacks",
      title: "production forward and backward control-flow enforcement",
      body: controlFlowAcceptance),
    hostedAcceptanceSecurityMachineCase(
      key: "security.shadow-stack", behavior: "shadow-stack-violation",
      title: "production shadow-stack violation enforcement",
      body: shadowStackAcceptance),
    hostedAcceptanceSecurityMachineCase(
      key: "security.return-control-flow", behavior: "return-control-flow-enforcement",
      title: "return-control-flow substitution enforcement",
      body: returnControlFlowAcceptance),
    hostedAcceptanceSecurityMachineCase(
      key: "security.indirect-control-flow", behavior: "indirect-control-flow-enforcement",
      title: "indirect-control-flow landing enforcement",
      body: indirectControlFlowAcceptance),
    hostedAcceptanceSecurityMachineCase(
      key: "security.code-pointer-integrity", behavior: "code-pointer-substitution",
      title: "code-pointer substitution authentication",
      body: codePointerIntegrityAcceptance),
  ]
}
