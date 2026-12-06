import Testing
import TarwinArchX64

private let nestedVMXFeatureControl = X64VMXFeatureControl.locked
  | X64VMXFeatureControl.enabledOutsideSMX
private let nestedVMXBasic = (UInt64(1) << 55) | (UInt64(1) << 31)
private let nestedVMXPrimary = UInt64(1) << (32 + X64VMXNestedControl.secondaryActivation)
private let nestedVMXSecondary = UInt64(1) << (32 + X64VMXNestedControl.vmcsShadowing)

private func vmxEvidence(
  featureControl: UInt64 = nestedVMXFeatureControl,
  basic: UInt64 = nestedVMXBasic,
  primary: UInt64 = nestedVMXPrimary,
  secondary: UInt64 = nestedVMXSecondary,
  cpuid: Bool = true
) -> X64VMXNestedEvidence {
  X64VMXNestedEvidence(
    vmxCPUID: cpuid,
    featureControl: featureControl,
    basic: basic,
    truePrimaryControls: primary,
    secondaryControls: secondary)
}

private func svmEvidence(
  cpuid: Bool = true,
  vmCR: UInt64 = 0,
  asidCount: UInt32 = 8,
  features: UInt64 = X64SVMNestedFeature.tarwinRequired
) -> X64SVMNestedEvidence {
  X64SVMNestedEvidence(
    svmCPUID: cpuid,
    vmCR: vmCR,
    asidCount: asidCount,
    featuresEDX: features)
}

@Test func vmxNestedEvidenceRequiresTheCompleteTrueControlClosure() {
  let complete = vmxEvidence()
  #expect(complete.hardwareClosure)
  #expect(complete.reachableThroughColdActivation)
  #expect(complete.usableInCurrentMachineState)

  #expect(!vmxEvidence(basic: nestedVMXBasic & ~(UInt64(1) << 55)).hardwareClosure)
  #expect(!vmxEvidence(basic: nestedVMXBasic & ~(UInt64(1) << 31)).hardwareClosure)
  #expect(!vmxEvidence(primary: 0).hardwareClosure)
  #expect(!vmxEvidence(secondary: 0).hardwareClosure)
  #expect(!vmxEvidence(cpuid: false).hardwareClosure)
}

@Test func vmxNestedFeatureControlStatesAreNotCollapsed() {
  let unlocked = vmxEvidence(featureControl: 0)
  #expect(unlocked.featureControlAdmission == .requiresLockAndEnable)
  #expect(unlocked.reachableThroughColdActivation)
  #expect(!unlocked.usableInCurrentMachineState)

  let lockedOff = vmxEvidence(featureControl: X64VMXFeatureControl.locked)
  #expect(lockedOff.featureControlAdmission == .lockedOff)
  #expect(!lockedOff.reachableThroughColdActivation)
  #expect(!lockedOff.usableInCurrentMachineState)

  let admitted = vmxEvidence()
  #expect(admitted.featureControlAdmission == .admitted)
  #expect(admitted.reachableThroughColdActivation)
  #expect(admitted.usableInCurrentMachineState)
}

@Test func vmxNestedIntersectionPreservesOnlySharedCapabilityAndWorstControlState() {
  let admitted = vmxEvidence()
  let unlocked = vmxEvidence(featureControl: 0)
  let withoutShadowControl = vmxEvidence(secondary: 0)

  let activationPending = admitted.intersected(with: unlocked)
  #expect(activationPending.featureControlAdmission == .requiresLockAndEnable)
  #expect(activationPending.reachableThroughColdActivation)
  #expect(!activationPending.usableInCurrentMachineState)

  let poisoned = admitted.intersected(
    with: vmxEvidence(featureControl: X64VMXFeatureControl.locked))
  #expect(poisoned.featureControlAdmission == .lockedOff)
  #expect(!poisoned.reachableThroughColdActivation)

  let narrowed = admitted.intersected(with: withoutShadowControl)
  #expect(!narrowed.vmcsShadowingAllowed)
  #expect(!narrowed.hardwareClosure)
  #expect(narrowed.secondaryActivationAllowed)
}

@Test func svmNestedEvidenceRequiresExactInterceptionClosure() {
  #expect(svmEvidence().usableNestedInterception)
  #expect(!svmEvidence(cpuid: false).usableNestedInterception)
  #expect(!svmEvidence(vmCR: X64SVMNestedMachine.svmDisableBit).usableNestedInterception)
  #expect(!svmEvidence(asidCount: 1).usableNestedInterception)

  for bit in [
    X64SVMNestedFeature.nestedPaging,
    X64SVMNestedFeature.nextRIPSave,
    X64SVMNestedFeature.flushByASID,
    X64SVMNestedFeature.decodeAssists,
    X64SVMNestedFeature.avic,
  ] {
    #expect(!svmEvidence(features: X64SVMNestedFeature.tarwinRequired & ~bit).usableNestedInterception)
  }
}

@Test func svmNestedIntersectionKeepsMinimumASIDsAndSharedFeatures() {
  let broad = svmEvidence(
    asidCount: 17,
    features: X64SVMNestedFeature.tarwinRequired | (UInt64(1) << 4))
  let narrow = svmEvidence(asidCount: 3)
  let common = broad.intersected(with: narrow)
  #expect(common.asidCount == 3)
  #expect(common.usableNestedInterception)
  #expect(!(common.intersected(with: svmEvidence(asidCount: 1))).usableNestedInterception)

  let disabled = broad.intersected(
    with: svmEvidence(vmCR: X64SVMNestedMachine.svmDisableBit))
  #expect(!disabled.usableNestedInterception)
}

@Test func nestedEvidenceSelectsOnlyOneUsableControlArchitecture() {
  let vmxOnly = X64NestedVirtualizationEvidence(vmx: vmxEvidence(), svm: nil)
  #expect(vmxOnly.uniqueUsableControlArchitecture == .vmx)

  let svmOnly = X64NestedVirtualizationEvidence(vmx: nil, svm: svmEvidence())
  #expect(svmOnly.uniqueUsableControlArchitecture == .svm)

  #expect(X64NestedVirtualizationEvidence(vmx: nil, svm: nil).uniqueUsableControlArchitecture == nil)
  #expect(
    X64NestedVirtualizationEvidence(vmx: vmxEvidence(), svm: svmEvidence())
      .uniqueUsableControlArchitecture == nil)
}

@Test func machineWideNestedEvidenceDropsFamiliesMissingOnAnyCPU() {
  var vmxThenMixed = X64NestedVirtualizationEvidenceSet()
  vmxThenMixed.insert(X64NestedVirtualizationEvidence(vmx: vmxEvidence(), svm: nil))
  vmxThenMixed.insert(X64NestedVirtualizationEvidence(vmx: vmxEvidence(featureControl: 0), svm: svmEvidence()))
  let common = vmxThenMixed.machineWideEvidence
  #expect(common?.vmx?.featureControlAdmission == .requiresLockAndEnable)
  #expect(common?.svm == nil)
  #expect(vmxThenMixed.uniqueUsableControlArchitecture == .vmx)

  var heterogeneous = X64NestedVirtualizationEvidenceSet()
  heterogeneous.insert(X64NestedVirtualizationEvidence(vmx: vmxEvidence(), svm: nil))
  heterogeneous.insert(X64NestedVirtualizationEvidence(vmx: nil, svm: svmEvidence()))
  #expect(heterogeneous.machineWideEvidence?.vmx == nil)
  #expect(heterogeneous.machineWideEvidence?.svm == nil)
  #expect(heterogeneous.uniqueUsableControlArchitecture == nil)
}

@Test func machineWideNestedEvidenceHasExactEmptyAndScaleBehavior() {
  var set = X64NestedVirtualizationEvidenceSet()
  #expect(set.machineWideEvidence == nil)
  #expect(set.uniqueUsableControlArchitecture == nil)

  var count: UInt32 = 0
  while count < 1024 {
    set.insert(
      X64NestedVirtualizationEvidence(
        vmx: vmxEvidence(featureControl: count == 0 ? nestedVMXFeatureControl : 0),
        svm: nil))
    count += 1
  }
  #expect(set.cpuCount == 1024)
  #expect(set.machineWideEvidence?.vmx?.featureControlAdmission == .requiresLockAndEnable)
  #expect(set.machineWideEvidence?.vmx?.hardwareClosure == true)
  #expect(set.uniqueUsableControlArchitecture == .vmx)
}
