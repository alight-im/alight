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

private func cpuAdmission(_ checks: inout Observations) -> Bool {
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

private func speculationAdmission(_ checks: inout Observations) -> Bool {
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

private func keyIsolation(_ checks: inout Observations) -> Bool {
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

func securityCases() -> [GuestCase] {
  [
    GuestCase("security.capability-only") { context in
      measuredSecurityBehavior(&context, behavior: "capability-only") { checks in
        capabilityOnly(&checks)
      }
    },
    GuestCase("security.cpu-admission") { context in
      measuredSecurityBehavior(&context, behavior: "cpu-admission") { checks in
        cpuAdmission(&checks)
      }
    },
    GuestCase("security.speculation-cpu-model") { context in
      measuredSecurityBehavior(&context, behavior: "speculative-execution-per-cpu-model") { checks in
        speculationAdmission(&checks)
      }
    },
    GuestCase("security.key-isolation") { context in
      measuredSecurityBehavior(&context, behavior: "key-isolation") { checks in
        keyIsolation(&checks)
      }
    },
    GuestCase("security.gated-writer") { context in
      measuredSecurityBehavior(&context, behavior: "page-table-tampering-through-gated-writer") {
        checks in
        gatedWriter(&checks)
      }
    },
  ]
}

// MARK: security.gated-writer

// The gated writer is the only path that may ever mutate protected kernel
// state, and it exists because ordinary mappings of that state must stay
// non-writable. The case proves the admission predicates by protected role
// and the writer's exact mask/open/validate/write/close/unmask ordering,
// including that a close failure is never reported as a write and never
// restores interrupts beside a possibly open alias.
private func gatedWriter(_ checks: inout Observations) -> Bool {
  let rx = MappingRights(writable: false, executable: true, user: false)
  let rw = MappingRights(writable: true, executable: false, user: false)
  let rwx = MappingRights(writable: true, executable: true, user: false)
  let userRX = MappingRights(writable: false, executable: true, user: true)
  checks.expect(
    protectedWriteAllowed(.pageTableEntry, role: .kernelCode, mapping: rx),
    "kernel code may be read-executed in the kernel")
  checks.expect(
    !protectedWriteAllowed(.pageTableEntry, role: .kernelCode, mapping: rw),
    "kernel code is never writable")
  checks.expect(
    !protectedWriteAllowed(.pageTableEntry, role: .anonymous, mapping: rwx),
    "no role is ever writable and executable at once")
  checks.expect(
    !protectedWriteAllowed(.pageTableEntry, role: .kernelData, mapping: rx),
    "kernel data is never executable")
  checks.expect(
    protectedWriteAllowed(.pageTableEntry, role: .signedImageCode, mapping: userRX),
    "signed image code is executable only in user mode")
  checks.expect(
    !protectedWriteAllowed(.pageTableEntry, role: .signedImageCode, mapping: rx),
    "signed image code is not kernel-executable")
  checks.expect(
    !protectedWriteAllowed(.pageTableEntry, role: .pageTable, mapping: rw),
    "a page-table page is never writable through a normal mapping")
  checks.expect(
    !protectedWriteAllowed(.pageTableEntry, role: .guestRam, mapping: rx),
    "guest memory is never executable")
  checks.expect(
    protectedWriteAllowed(
      .handleRights, role: .anonymous, mapping: rw, oldRights: 0b1111, newRights: 0b0101),
    "handle rights may narrow to a subset")
  checks.expect(
    !protectedWriteAllowed(
      .handleRights, role: .anonymous, mapping: rw, oldRights: 0b0101, newRights: 0b0111),
    "handle rights may never widen through the writer")
  checks.expect(
    !protectedWriteAllowed(
      .entitlementRecord, role: .anonymous, mapping: rw, oldRights: 0, newRights: 1),
    "an entitlement record cannot gain a bit it never held")
  checks.expect(
    protectedWriteAllowed(
      .codeSigningState, role: .anonymous, mapping: rw, codeStateValid: true),
    "code-signing state writes need the owner's exact validation")
  checks.expect(
    !protectedWriteAllowed(
      .codeSigningState, role: .anonymous, mapping: rw, codeStateValid: false),
    "unvalidated code-signing state is never written")

  // The writer masks interrupts before inspecting its reentrancy state and
  // restores exactly the token the mask returned, even for a nested refusal.
  var sequence: UInt64 = 0
  var operations: UInt64 = 0
  func operation(_ code: UInt64) {
    sequence |= code << (operations * 8)
    operations &+= 1
  }
  var writer = GatedWriter()
  let written = writer.write(
    validate: {
      operation(3)
      return true
    },
    maskInterrupts: {
      operation(1)
      return 41
    },
    openAlias: {
      operation(2)
      return true
    },
    writeBytes: {
      operation(4)
      return true
    },
    closeAlias: {
      operation(5)
      return true
    },
    unmaskInterrupts: { token in
      if token == 41 { operation(6) }
    })
  checks.expect(written == .written, "a validated write completes")
  checks.expect(
    operations == 6 && sequence == 0x060504030201,
    "the writer masks, opens, validates, writes, closes and only then unmasks")

  operations = 0
  sequence = 0
  let invalid = writer.write(
    validate: { false },
    maskInterrupts: { 7 },
    openAlias: { true },
    writeBytes: {
      operation(9)
      return true
    },
    closeAlias: { true },
    unmaskInterrupts: { _ in })
  checks.expect(invalid == .invalid, "a failed validation is not a write")
  checks.expect(operations == 0, "a failed validation never reaches the write")

  operations = 0
  sequence = 0
  let closeFails = writer.write(
    validate: { true },
    maskInterrupts: { 3 },
    openAlias: { true },
    writeBytes: { true },
    closeAlias: { false },
    unmaskInterrupts: { _ in operation(9) })
  checks.expect(closeFails == .aliasCloseFailed, "a close failure is its own outcome")
  checks.expect(
    operations == 0,
    "a close failure never restores interrupts beside a possibly open alias")
  operations = 0
  sequence = 0
  let afterFatal = writer.write(
    validate: { true },
    maskInterrupts: { 3 },
    openAlias: { true },
    writeBytes: { true },
    closeAlias: { true },
    unmaskInterrupts: { _ in })
  checks.expect(
    afterFatal == .busy,
    "the writer stays busy after a fatal close failure rather than racing the unknown alias")
  return true
}
