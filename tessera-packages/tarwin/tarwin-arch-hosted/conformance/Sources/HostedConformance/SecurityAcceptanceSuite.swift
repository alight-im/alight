import TarwinArchHostedMachine
import TarwinSecurity

// Acceptance Security-suite cases over the hosted machine. Unlike the
// supplemental `hosted.security.*` mechanism cases, these use exact catalog
// keys because they execute tarwin-security's production admission and key
// lifecycle predicates themselves. The evidence still names the
// `tarwin-hosted` system in its index, so it remains development evidence
// rather than native acceptance.

private struct HostedSecurityChecks {
  var failureCount = 0
  var failures: [String] = []

  mutating func expect(_ condition: Bool, _ observation: String) {
    if !condition {
      failureCount += 1
      failures.append(observation)
    }
  }
}

private func hostedAcceptanceSecurityCase(
  key: String, behavior: String, title: String,
  body: @escaping @Sendable (inout HostedSecurityChecks) -> Bool
) -> HostedCase {
  HostedCase(key: key, suite: HostedSuiteName.security, title: title) { context in
    guard let result = context.onCPU(0, {
      var checks = HostedSecurityChecks()
      let completed = body(&checks)
      return (completed, checks.failureCount, checks.failures)
    }) else {
      return .notVerified("the hosted machine refused the security case CPU")
    }
    let (completed, failureCount, failures) = result
    let outcome: String
    if completed {
      outcome = failureCount == 0 ? "completed-passed" : "completed-failed"
    } else {
      outcome = failureCount == 0 ? "incomplete" : "failed-incomplete"
    }
    let rows = ["security-behavior\t\(behavior)\t\(outcome)"]
      + failures.map { "security-observation\t" + $0 }
    return outcome == "completed-passed"
      ? .passed("the production security admission behavior held on the hosted CPU", rows: rows)
      : .failed("the production security admission behavior did not complete exactly", rows: rows)
  }
}

// MARK: security.capability-only

private func capabilityOnly(_ checks: inout HostedSecurityChecks) -> Bool {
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

// MARK: security.cpu-admission

private func aarch64AdmissionFeatures() -> CpuFeatures {
  CpuFeatures(
    rawValue: CpuFeatures.aarch64Base.rawValue | CpuFeatures.aarch64VHE.rawValue
      | CpuFeatures.aarch64PAN.rawValue | CpuFeatures.aarch64PAN2.rawValue
      | CpuFeatures.aarch64TGran16.rawValue | CpuFeatures.gicv3.rawValue
      | CpuFeatures.genericTimer.rawValue | CpuFeatures.psci11.rawValue)
}

private func x64AdmissionFeatures() -> CpuFeatures {
  CpuFeatures(
    rawValue: CpuFeatures.x64v3.rawValue | CpuFeatures.cetUser.rawValue
      | CpuFeatures.cetSupervisor.rawValue | CpuFeatures.smep.rawValue
      | CpuFeatures.smap.rawValue | CpuFeatures.umip.rawValue | CpuFeatures.x2apic.rawValue
      | CpuFeatures.invariantTsc.rawValue | CpuFeatures.tscDeadline.rawValue)
}

private func rv64AdmissionFeatures() -> CpuFeatures {
  CpuFeatures(
    rawValue: CpuFeatures.rv64Base.rawValue | CpuFeatures.riscvH.rawValue
      | CpuFeatures.sstc.rawValue | CpuFeatures.svpbmt.rawValue
      | CpuFeatures.svinval.rawValue | CpuFeatures.svnapot.rawValue | CpuFeatures.sv48.rawValue
      | CpuFeatures.zicfiss.rawValue | CpuFeatures.zicfilp.rawValue | CpuFeatures.aia.rawValue
      | CpuFeatures.sbi2.rawValue)
}

private func cpuAdmission(_ checks: inout HostedSecurityChecks) -> Bool {
  let arm = aarch64AdmissionFeatures()
  checks.expect(cpuSupported(.aarch64, features: arm), "a complete aarch64 CPU is admitted")
  for feature in [
    CpuFeatures.aarch64Base, .aarch64VHE, .aarch64PAN, .aarch64PAN2, .aarch64TGran16,
    .gicv3, .genericTimer, .psci11,
  ] {
    checks.expect(
      !cpuSupported(.aarch64, features: arm.subtracting(feature)),
      "aarch64 admission refuses a CPU missing one mandatory feature")
  }

  let x64 = x64AdmissionFeatures()
  checks.expect(
    cpuSupported(.x64, features: x64.union(.vmxEptUnrestrictedPosted)),
    "a complete x64 CPU with VMX EPT, unrestricted guest and posted interrupts is admitted")
  checks.expect(
    cpuSupported(.x64, features: x64.union(.svmNptAvic)),
    "a complete x64 CPU with SVM NPT and AVIC is admitted")
  checks.expect(
    !cpuSupported(.x64, features: x64),
    "x64 admission refuses a CPU with neither virtualization implementation")
  for feature in [
    CpuFeatures.x64v3, .cetUser, .cetSupervisor, .smep, .smap, .umip, .x2apic,
    .invariantTsc, .tscDeadline,
  ] {
    checks.expect(
      !cpuSupported(.x64, features: x64.union(.vmxEptUnrestrictedPosted).subtracting(feature)),
      "x64 admission refuses a CPU missing one mandatory feature")
  }

  let rv64 = rv64AdmissionFeatures()
  checks.expect(cpuSupported(.rv64, features: rv64), "a complete rv64 CPU is admitted")
  for feature in [
    CpuFeatures.rv64Base, .riscvH, .sstc, .svpbmt, .svinval, .svnapot, .sv48,
    .zicfiss, .zicfilp, .aia, .sbi2,
  ] {
    checks.expect(
      !cpuSupported(.rv64, features: rv64.subtracting(feature)),
      "rv64 admission refuses a CPU missing one mandatory feature")
  }

  checks.expect(
    !cpuSupported(.aarch64, features: x64.union(.vmxEptUnrestrictedPosted))
      && !cpuSupported(.x64, features: arm)
      && !cpuSupported(.rv64, features: arm),
    "another architecture's feature inventory is never admission evidence")

  checks.expect(
    [arm, arm].withUnsafeBufferPointer { cpuSetSupported(.aarch64, cpus: $0) },
    "a nonempty set of complete aarch64 CPUs is admitted")
  checks.expect(
    [arm, arm.subtracting(.aarch64PAN), arm].withUnsafeBufferPointer {
      !cpuSetSupported(.aarch64, cpus: $0)
    },
    "one unsupported CPU refuses the whole SMP machine")
  checks.expect(
    [arm].withUnsafeBufferPointer { buffer in
      !cpuSetSupported(.aarch64, cpus: UnsafeBufferPointer(start: nil, count: 0))
        && cpuSetSupported(.aarch64, cpus: buffer)
    },
    "an empty CPU set is refused while a singleton complete set is admitted")
  return true
}

// MARK: security.speculation-cpu-model

private func speculationAdmission(_ checks: inout HostedSecurityChecks) -> Bool {
  let train: UInt32 = 2611
  let table = seedMitigationTable(train: train)
  let full = SpeculativeMitigations(
    rawValue: SpeculativeMitigations.branchHistoryClearOnEntry.rawValue
      | SpeculativeMitigations.enhancedBranchIsolation.rawValue
      | SpeculativeMitigations.returnStackFill.rawValue
      | SpeculativeMitigations.processPredictorBarrier.rawValue
      | SpeculativeMitigations.guestEntryFlush.rawValue
      | SpeculativeMitigations.guestExitFlush.rawValue
      | SpeculativeMitigations.userIndexMasking.rawValue
      | SpeculativeMitigations.coreScheduling.rawValue)

  let qemuArm = CpuModelIdentifier.aarch64(implementer: 0, part: 0x51, variant: 0, revision: 0)
  let intel = CpuModelIdentifier.x64(vendor: x64VendorIntel, family: 6, model: 0x8e, stepping: 2)
  let rvQemu = CpuModelIdentifier.rv64(vendor: 0, architecture: 0, implementation: 0)
  checks.expect(
    table.model(for: qemuArm, runningTrain: train) != nil
      && table.model(for: intel, runningTrain: train) != nil
      && table.model(for: rvQemu, runningTrain: train) != nil,
    "the train table knows the QEMU and reference CPU models of all three architectures")
  checks.expect(
    table.model(for: qemuArm, runningTrain: train &+ 1) == nil,
    "a table of another train is never consulted")
  checks.expect(
    table.model(for: .x64(vendor: 0x1234, family: 6, model: 0, stepping: 0), runningTrain: train)
      == nil,
    "an unknown CPU model has no weaker fallback")

  func admission(
    _ architecture: CpuArchitecture, _ cpus: [CpuSpeculationState], running: UInt32 = train
  ) -> MachineSpeculationPolicy? {
    cpus.withUnsafeBufferPointer {
      bootSpeculationAdmission(architecture, table: table, runningTrain: running, cpus: $0)
    }
  }

  let armCPU = CpuSpeculationState(identifier: qemuArm, active: full)
  if let policy = admission(.aarch64, [armCPU, armCPU]) {
    checks.expect(
      policy.processPredictorBarrier && policy.coreScheduling,
      "admission publishes the process barrier and core scheduling the model requires")
  } else {
    checks.expect(false, "a fully mitigated known aarch64 machine is admitted")
  }
  checks.expect(
    admission(.aarch64, []) == nil,
    "a machine with no CPUs is refused")
  checks.expect(
    admission(.aarch64, [armCPU], running: train &+ 1) == nil,
    "a machine is refused when the running train does not match its mitigation table")
  checks.expect(
    admission(.x64, [armCPU]) == nil,
    "a model row of another architecture does not admit a CPU")

  let withoutMask = CpuSpeculationState(
    identifier: qemuArm, active: full.subtracting(.userIndexMasking))
  checks.expect(
    admission(.aarch64, [withoutMask]) == nil,
    "user-index masking is mandatory on every CPU model")
  let threadedModel = table.model(for: qemuArm, runningTrain: train)
  checks.expect(
    threadedModel?.vulnerableToSiblingLeak == true
      && admission(
        .aarch64,
        [CpuSpeculationState(identifier: qemuArm, active: full.subtracting(.coreScheduling))])
        == nil,
    "a sibling-leaking CPU is refused without core scheduling")
  let withoutBarrier = CpuSpeculationState(
    identifier: qemuArm, active: full.subtracting(.processPredictorBarrier))
  checks.expect(
    admission(.aarch64, [withoutBarrier]) == nil,
    "a CPU is refused when its row's process-switch mitigation is absent")
  checks.expect(
    admission(.aarch64, [armCPU, withoutMask]) == nil,
    "one incompletely mitigated CPU refuses the whole machine")

  if let model = threadedModel {
    checks.expect(
      mitigationsComplete(model, active: full),
      "complete active mitigations satisfy the model")
    checks.expect(
      !mitigationsComplete(model, active: full.subtracting(.userIndexMasking)),
      "index masking cannot be omitted even when a row does not name it separately")
    checks.expect(
      processSwitchNeedsPredictorBarrier(sameJob: false, model: model)
        && !processSwitchNeedsPredictorBarrier(sameJob: true, model: model),
      "the predictor barrier applies exactly to switches across jobs")
    checks.expect(
      !siblingPairAllowed(model: model, firstJob: 1, secondJob: 2)
        && siblingPairAllowed(model: model, firstJob: 1, secondJob: 1)
        && siblingPairAllowed(model: model, firstJob: nil, secondJob: 2),
      "sibling hardware threads share one job or idle")
  }
  return true
}


// MARK: security.key-isolation

private func keyIsolation(_ checks: inout HostedSecurityChecks) -> Bool {
  let measurement = Measurement256(w0: 1, w1: 2, w2: 3, w3: 4)
  let wrongMeasurement = Measurement256(w0: 1, w1: 2, w2: 3, w3: 5)
  let bootMeasurements = BootMeasurements(
    bootSet: measurement, bootConfiguration: measurement, earlyProcesses: measurement,
    systemSnapshot: measurement, softRebootBootSet: measurement)
  let wrongMeasurements = BootMeasurements(
    bootSet: wrongMeasurement, bootConfiguration: measurement, earlyProcesses: measurement,
    systemSnapshot: measurement, softRebootBootSet: measurement)

  checks.expect(
    KernelKey(id: 0, kind: .filesystem, reference: 1) == nil
      && KernelKey(id: 1, kind: .filesystem, reference: 0) == nil,
    "a zero object identity or backend reference is malformed")
  checks.expect(
    KernelKey(id: 4, kind: .sealedBoot, reference: 99)?.state == .retired,
    "a boot key with no measurement state is born retired")

  guard var bootKey = KernelKey(
    id: 1, kind: .sealedBoot, reference: 77, sealedTo: bootMeasurements)
  else {
    checks.expect(false, "a valid sealed boot key is created")
    return false
  }
  checks.expect(bootKey.state == .sealed, "a sealed boot key starts sealed")
  checks.expect(
    bootKey.operate({ reference in reference }) == nil,
    "a sealed key performs no operation")

  var wrongBackendCalled = false
  checks.expect(
    !bootKey.unseal(boot: wrongMeasurements) { _, _ in
      wrongBackendCalled = true
      return true
    } && !wrongBackendCalled && bootKey.state == .sealed,
    "wrong boot measurements never reach the secure backend and never unseal")

  var refusedReference: UInt64 = 0
  checks.expect(
    !bootKey.unseal(boot: bootMeasurements) { reference, proofMeasurements in
      refusedReference = reference
      return proofMeasurements == bootMeasurements && false
    } && refusedReference == 77 && bootKey.state == .sealed,
    "a backend refusal leaves the boot key sealed")

  var proofCalls = 0
  var proofBinding = true
  checks.expect(
    bootKey.unseal(boot: bootMeasurements) { reference, proofMeasurements in
      proofCalls &+= 1
      proofBinding = proofBinding && reference == 77 && proofMeasurements == bootMeasurements
      return true
    } && proofCalls == 1 && proofBinding && bootKey.state == .ready,
    "the exact measurements and the backend's proof unseal this key object")
  checks.expect(
    bootKey.operate({ reference in reference == 77 }) == true,
    "a ready key's backend operation receives only its opaque reference")

  guard var userKey = KernelKey(id: 2, kind: .user, reference: 88) else {
    checks.expect(false, "a valid user key is created")
    return false
  }
  checks.expect(userKey.state == .locked, "a user key starts locked")
  checks.expect(
    userKey.operate({ reference in reference }) == nil,
    "a locked user key performs no operation")
  var wrongProof = false
  checks.expect(
    !userKey.unlockUser { reference in
      wrongProof = reference == 88
      return false
    } && wrongProof && userKey.state == .locked,
    "a credential proof failure leaves the user key locked")
  checks.expect(
    !userKey.unlockUser { reference in reference == 99 },
    "a proof minted for another key reference is not unlock evidence")
  checks.expect(
    userKey.unlockUser { reference in reference == 88 }
      && userKey.operate({ reference in reference == 88 }) == true,
    "the credential proof for this exact reference unlocks the key")
  var relockReference: UInt64 = 0
  checks.expect(
    userKey.lockUser { reference in
      relockReference = reference
      return true
    } && relockReference == 88 && userKey.state == .locked,
    "relocking drops the clear backend key for this reference")
  checks.expect(
    userKey.operate({ reference in reference }) == nil,
    "a relocked user key performs no operation")

  var zeroized: UInt64 = 0
  checks.expect(
    userKey.retire { reference in
      zeroized = reference
      return true
    } && zeroized == 88 && userKey.state == .retired,
    "retirement zeroizes the backend reference exactly once")
  checks.expect(
    userKey.operate({ reference in reference }) == nil
      && !userKey.retire(zeroizeReference: { _ in true }),
    "a retired key never operates and is not retired twice")

  guard var uncertain = KernelKey(id: 3, kind: .filesystem, reference: 99) else {
    checks.expect(false, "a valid file-system key is created")
    return false
  }
  checks.expect(uncertain.state == .ready, "a file-system key starts ready")
  checks.expect(
    !uncertain.retire(zeroizeReference: { reference in reference == 99 && false })
      && uncertain.state == .retired
      && uncertain.operate({ reference in reference }) == nil,
    "uncertain backend zeroization still retires the kernel object")
  return true
}


/// The implemented acceptance security cases, in catalog order.
func securityAcceptanceCases() -> [HostedCase] {
  [
    hostedAcceptanceSecurityCase(
      key: "security.speculation-cpu-model",
      behavior: "speculative-execution-per-cpu-model",
      title: "train-versioned CPU mitigation admission and switch policy",
      body: speculationAdmission),
    hostedAcceptanceSecurityCase(
      key: "security.capability-only", behavior: "capability-only",
      title: "capability-only sandbox authority admission",
      body: capabilityOnly),
    hostedAcceptanceSecurityCase(
      key: "security.cpu-admission", behavior: "cpu-admission",
      title: "mandatory architecture feature and SMP-set admission",
      body: cpuAdmission),
    hostedAcceptanceSecurityCase(
      key: "security.key-isolation", behavior: "key-isolation",
      title: "sealed, locked, ready and retired kernel key isolation",
      body: keyIsolation),
  ]
}
