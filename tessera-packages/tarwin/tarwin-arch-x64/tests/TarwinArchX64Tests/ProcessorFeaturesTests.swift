import Testing
import TarwinArchX64

@Test func namedFeaturesRequireEveryCpuidBit() {
  var snapshot = [UInt64](repeating: 0, count: 32)
  snapshot[0] = 13
  snapshot[4] = 0x80000007
  let required = [
    (10, [0, 1, 9, 12, 13, 19, 20, 22, 23, 25, 26, 28, 29, 30]),
    (13, [3, 5, 7, 8, 9, 18, 20]), (14, [2, 7, 9, 10]), (15, [20]), (18, [0, 5]), (24, [0, 1, 2]),
  ]
  for (row, bits) in required {
    for bit in bits { snapshot[row] |= 1 << bit }
  }
  func read(_ words: [UInt64]) -> X64TargetFeatures? {
    words.withUnsafeBufferPointer { X64TargetFeatures($0) }
  }
  #expect(read(snapshot)?.namedBaseline == true)
  #expect(read(snapshot)?.smep == true && read(snapshot)?.smap == true && read(snapshot)?.umip == true)
  for (row, bits) in required {
    for bit in bits {
      var lacking = snapshot
      lacking[row] ^= 1 << bit
      #expect(read(lacking)?.namedBaseline == false)
    }
  }
  #expect(read(snapshot)?.deadlineTimer == false && read(snapshot)?.invariantCounter == false)
  snapshot[10] |= 1 << 24
  snapshot[23] |= 1 << 8
  #expect(read(snapshot)?.deadlineTimer == true && read(snapshot)?.invariantCounter == true)
  #expect(read(Array(snapshot.dropLast())) == nil)
  snapshot[0] = 12
  #expect(read(snapshot) == nil)
  snapshot[0] = 13
  snapshot[4] -= 1
  #expect(read(snapshot) == nil)
}

@Test func mandatoryCompleteRequiresExactHypervisorEvidence() {
  var snapshot = [UInt64](repeating: 0, count: 32)
  snapshot[0] = 13
  snapshot[4] = 0x80000007
  let required = [
    (10, [0, 1, 5, 9, 12, 13, 19, 20, 21, 22, 23, 24, 25, 26, 28, 29, 30]),
    (11, [4, 5, 9, 16]),
    (13, [3, 5, 7, 8, 9, 18, 20]), (14, [2, 7, 9, 10]), (15, [20]),
    (18, [0, 5]), (23, [8]), (24, [0, 1, 2]),
  ]
  for (row, bits) in required {
    for bit in bits { snapshot[row] |= 1 << bit }
  }
  func read(_ words: [UInt64]) -> X64TargetFeatures {
    words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }
  func controlMSR(_ allowedOnes: [Int]) -> UInt64 {
    var result: UInt64 = 0
    for bit in allowedOnes { result |= UInt64(1) << UInt64(32 + bit) }
    return result
  }
  func vmxEvidence(
    pin: UInt64, primary: UInt64, secondary: UInt64, eptCap: UInt64
  ) -> X64HypervisorEvidence {
    X64HypervisorEvidence(
      vmxCPUID: true, pinBasedControls: pin, primaryControls: primary,
      secondaryControls: secondary, eptVpidCapability: eptCap,
      svmCPUID: false, svmFeaturesEDX: 0
    )
  }
  let pin = controlMSR([7]), primary = controlMSR([31]), secondary = controlMSR([1, 7])
  let eptCap = (UInt64(1) << 6) | (UInt64(1) << 14)
  let features = read(snapshot)
  #expect(features.nonVirtualizationMandatoryComplete)
  #expect(features.pageAttributeTable)
  var withoutPAT = snapshot
  withoutPAT[11] &= ~(UInt64(1) << 16)
  #expect(!read(withoutPAT).nonVirtualizationMandatoryComplete)
  #expect(vmxEvidence(pin: pin, primary: primary, secondary: secondary, eptCap: eptCap).vmxMandatory)
  #expect(features.mandatoryComplete(hypervisor: vmxEvidence(
    pin: pin, primary: primary, secondary: secondary, eptCap: eptCap)))

  let vmxDrops: [(UInt64, UInt64, UInt64, UInt64)] = [
    (0, primary, secondary, eptCap), (pin, 0, secondary, eptCap),
    (pin, primary, controlMSR([7]), eptCap), (pin, primary, controlMSR([1]), eptCap),
    (pin, primary, secondary, UInt64(1) << 14), (pin, primary, secondary, UInt64(1) << 6),
  ]
  for drop in vmxDrops {
    #expect(!vmxEvidence(pin: drop.0, primary: drop.1, secondary: drop.2, eptCap: drop.3).vmxMandatory)
  }

  let svmEDX = UInt64(1) | (UInt64(1) << 13)
  let svm = X64HypervisorEvidence(
    vmxCPUID: false, pinBasedControls: 0, primaryControls: 0, secondaryControls: 0,
    eptVpidCapability: 0, svmCPUID: true, svmFeaturesEDX: svmEDX
  )
  #expect(svm.svmMandatory && features.mandatoryComplete(hypervisor: svm))
  for bit in [0, 13] {
    let lacking = X64HypervisorEvidence(
      vmxCPUID: false, pinBasedControls: 0, primaryControls: 0, secondaryControls: 0,
      eptVpidCapability: 0, svmCPUID: true, svmFeaturesEDX: svmEDX ^ (UInt64(1) << UInt64(bit))
    )
    #expect(!lacking.mandatoryComplete)
  }
}

@Test func amdIBPBEvidenceUsesOnlyTheExtendedLeaf80000008Rows() {
  var snapshot = [UInt64](repeating: 0, count: 40)
  snapshot[0] = 13
  snapshot[4] = 0x80000008
  func read(_ words: [UInt64]) -> X64TargetFeatures {
    words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }

  // Word 29 belongs to leaf 8000000A in the fixed snapshot. Its bit 12 is
  // SVM/ASID information, never AMD IBPB evidence.
  snapshot[29] = 1 << 12
  #expect(!read(snapshot).indirectBranchPredictionBarrier)

  snapshot[37] = 1 << 12
  #expect(read(snapshot).indirectBranchPredictionBarrier)

  // A producer that has not grown the optional rows supplies no AMD evidence,
  // even when its extended maximum covers the leaf.
  let short = Array(snapshot.prefix(36))
  #expect(!read(short).indirectBranchPredictionBarrier)

  // The Intel architectural enumeration remains sufficient without leaf
  // 80000008.
  var intel = [UInt64](repeating: 0, count: 32)
  intel[0] = 13
  intel[4] = 0x80000007
  intel[15] = 1 << 26
  #expect(read(intel).indirectBranchPredictionBarrier)
}

@Test func amxEvidenceRequiresTileXCR0AndXFDStateControl() {
  let completeEDX = (UInt64(1) << 22) | (UInt64(1) << 24) | (UInt64(1) << 25)
  let xcr0 = x64XSaveAMXComponentMask
  let xfd = UInt64(1) << 4
  let complete = X64AMXFeatureEvidence(
    cpuid7EDX: completeEDX, xsaveSubleaf1EAX: xfd, xcr0Low32: xcr0)
  #expect(complete.tile && complete.bf16 && complete.int8)
  #expect(complete.xfd && complete.xcr0Components && complete.usableLazyAMX)

  #expect(!X64AMXFeatureEvidence(
    cpuid7EDX: completeEDX & ~(UInt64(1) << 24), xsaveSubleaf1EAX: xfd, xcr0Low32: xcr0
  ).usableLazyAMX)
  #expect(!X64AMXFeatureEvidence(
    cpuid7EDX: completeEDX, xsaveSubleaf1EAX: 0, xcr0Low32: xcr0
  ).usableLazyAMX)
  #expect(!X64AMXFeatureEvidence(
    cpuid7EDX: completeEDX, xsaveSubleaf1EAX: xfd, xcr0Low32: UInt64(1) << 17
  ).usableLazyAMX)
  #expect(!X64AMXFeatureEvidence(
    cpuid7EDX: completeEDX, xsaveSubleaf1EAX: xfd, xcr0Low32: UInt64(1) << 18
  ).usableLazyAMX)
  // Arithmetic subsets are independent user-visible instruction evidence;
  // neither one changes the state the kernel must preserve.
  let tileOnly = X64AMXFeatureEvidence(
    cpuid7EDX: UInt64(1) << 24, xsaveSubleaf1EAX: xfd, xcr0Low32: xcr0)
  #expect(tileOnly.usableLazyAMX && !tileOnly.bf16 && !tileOnly.int8)
}

@Test func machineWideAdmissionIntersectsOptionalFactsAndVirtualizationEvidence() {
  func controlMSR(_ allowedOnes: [Int]) -> UInt64 {
    var result: UInt64 = 0
    for bit in allowedOnes { result |= UInt64(1) << UInt64(32 + bit) }
    return result
  }
  let pin = controlMSR([7]), primary = controlMSR([31]), secondary = controlMSR([1, 7])
  let eptCap = (UInt64(1) << 6) | (UInt64(1) << 14)
  func vmx(_ complete: Bool = true) -> X64HypervisorEvidence {
    X64HypervisorEvidence(
      vmxCPUID: true,
      pinBasedControls: complete ? pin : 0,
      primaryControls: complete ? primary : 0,
      secondaryControls: complete ? secondary : 0,
      eptVpidCapability: complete ? eptCap : 0,
      svmCPUID: false, svmFeaturesEDX: 0)
  }
  func svm(_ complete: Bool = true) -> X64HypervisorEvidence {
    X64HypervisorEvidence(
      vmxCPUID: false, pinBasedControls: 0, primaryControls: 0, secondaryControls: 0,
      eptVpidCapability: 0, svmCPUID: true,
      svmFeaturesEDX: complete ? UInt64(1) | (UInt64(1) << 13) : 0)
  }
  func target(pks: Bool, la57: Bool, ibpb: Bool, dropX2APIC: Bool = false) -> X64TargetFeatures {
    var snapshot = [UInt64](repeating: 0, count: 32)
    snapshot[0] = 13
    snapshot[4] = 0x80000007
    let required = [
      (10, [0, 1, 5, 9, 12, 13, 19, 20, 21, 22, 23, 24, 25, 26, 28, 29, 30]),
      (11, [4, 5, 9, 16]),
      (13, [3, 5, 7, 8, 9, 18, 20]), (14, [2, 7, 9, 10]), (15, [20]),
      (18, [0, 5]), (23, [8]), (24, [0, 1, 2]),
    ]
    for (row, bits) in required {
      for bit in bits { snapshot[row] |= UInt64(1) << UInt64(bit) }
    }
    if pks { snapshot[14] |= UInt64(1) << 31 }
    if la57 { snapshot[14] |= UInt64(1) << 16 }
    if ibpb { snapshot[15] |= UInt64(1) << 26 }
    if dropX2APIC { snapshot[10] &= ~(UInt64(1) << 21) }
    return snapshot.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }

  let first = X64CPUFeatureEvidence(target: target(pks: true, la57: true, ibpb: true), hypervisor: vmx())
  let second = X64CPUFeatureEvidence(target: target(pks: false, la57: true, ibpb: true), hypervisor: vmx())
  var machine = X64ProcessorSetFeatures()
  machine.insert(first)
  #expect(machine.featureIsMachineWide(.supervisorProtectionKeys))
  machine.insert(second)

  #expect(machine.cpuCount == 2)
  #expect(machine.supportsTarwin)
  #expect(machine.machineWideHypervisorInterface)
  #expect(!machine.featureIsMachineWide(.supervisorProtectionKeys))
  #expect(machine.featureIsMachineWide(.la57))
  #expect(machine.featureIsMachineWide(.indirectBranchPredictionBarrier))

  var mixed = X64ProcessorSetFeatures()
  mixed.insert(first)
  mixed.insert(X64CPUFeatureEvidence(target: target(pks: true, la57: true, ibpb: true), hypervisor: svm()))
  #expect(mixed.supportsTarwin)
  #expect(!mixed.machineWideHypervisorInterface)

  var deficient = X64ProcessorSetFeatures()
  deficient.insert(first)
  deficient.insert(X64CPUFeatureEvidence(
    target: target(pks: true, la57: true, ibpb: true, dropX2APIC: true), hypervisor: vmx()))
  #expect(!deficient.supportsTarwin)

  var noVirtualization = X64ProcessorSetFeatures()
  noVirtualization.insert(X64CPUFeatureEvidence(
    target: target(pks: true, la57: true, ibpb: true), hypervisor: vmx(false)))
  #expect(!noVirtualization.supportsTarwin)
  #expect(X64ProcessorSetFeatures().supportsTarwin == false)
}

@Test func cacheMaintenanceEvidenceIsPartOfProcessorSnapshotAndMachineIntersection() {
  func target(lineUnits: UInt64?, clflushopt: Bool = false, clwb: Bool = false) -> X64TargetFeatures {
    var snapshot = [UInt64](repeating: 0, count: 32)
    snapshot[0] = 13
    snapshot[4] = 0x80000007
    if let lineUnits {
      snapshot[9] = lineUnits << 8
      snapshot[11] = UInt64(1) << 19
    }
    if clflushopt { snapshot[13] |= UInt64(1) << 23 }
    if clwb { snapshot[13] |= UInt64(1) << 24 }
    return snapshot.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }
  let noHypervisor = X64HypervisorEvidence(
    vmxCPUID: false, pinBasedControls: 0, primaryControls: 0, secondaryControls: 0,
    eptVpidCapability: 0, svmCPUID: false, svmFeaturesEDX: 0)

  let narrow = target(lineUnits: 8, clflushopt: true, clwb: true)
  #expect(narrow.cacheLineMaintenance != nil)
  #expect(narrow.optionalFeatures.contains(.cacheLineMaintenance))
  #expect(target(lineUnits: nil).cacheLineMaintenance == nil)

  var machine = X64ProcessorSetFeatures()
  machine.insert(X64CPUFeatureEvidence(target: narrow, hypervisor: noHypervisor))
  machine.insert(X64CPUFeatureEvidence(
    target: target(lineUnits: 16, clflushopt: true), hypervisor: noHypervisor))
  #expect(machine.commonCacheLineMaintenance?.lineBytes == 64)
  #expect(
    machine.commonCacheLineMaintenance.map {
      x64CacheMaintenanceInstruction(for: .writeBack, features: $0)
    } == .clflushopt)

  machine.insert(X64CPUFeatureEvidence(target: target(lineUnits: nil), hypervisor: noHypervisor))
  #expect(machine.commonCacheLineMaintenance == nil)
}
