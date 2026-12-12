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
      svmCPUID: false, svmFeaturesEDX: 0, svmASIDCount: 0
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

  let invalidationCap = eptCap
    | X64EPTInvalidationCapabilities.instructionBit
    | X64EPTInvalidationCapabilities.singleContextBit
    | X64VPIDInvalidationCapabilities.instructionBit
    | X64VPIDInvalidationCapabilities.allContextsBit
  let invalidationEvidence = vmxEvidence(
    pin: pin, primary: primary, secondary: secondary, eptCap: invalidationCap)
  #expect(invalidationEvidence.eptInvalidation.instruction)
  #expect(invalidationEvidence.eptInvalidation.singleContext)
  #expect(!invalidationEvidence.eptInvalidation.allContexts)
  #expect(invalidationEvidence.vpidInvalidation.instruction)
  #expect(invalidationEvidence.vpidInvalidation.supports(.allContexts))
  #expect(!invalidationEvidence.vpidInvalidation.supports(.individualAddress))

  let vmxDrops: [(UInt64, UInt64, UInt64, UInt64)] = [
    (0, primary, secondary, eptCap), (pin, 0, secondary, eptCap),
    (pin, primary, controlMSR([7]), eptCap), (pin, primary, controlMSR([1]), eptCap),
    (pin, primary, secondary, UInt64(1) << 14), (pin, primary, secondary, UInt64(1) << 6),
  ]
  for drop in vmxDrops {
    #expect(!vmxEvidence(pin: drop.0, primary: drop.1, secondary: drop.2, eptCap: drop.3).vmxMandatory)
  }

  let svmEDX = UInt64(1) | (UInt64(1) << 13) | (UInt64(1) << 6)
  let svm = X64HypervisorEvidence(
    vmxCPUID: false, pinBasedControls: 0, primaryControls: 0, secondaryControls: 0,
    eptVpidCapability: 0, svmCPUID: true, svmFeaturesEDX: svmEDX, svmASIDCount: 16
  )
  #expect(svm.svmMandatory && features.mandatoryComplete(hypervisor: svm))
  #expect(svm.svmASIDCount == 16 && svm.svmTLBFlush.flushByASID)
  let oneASID = X64HypervisorEvidence(
    vmxCPUID: false, pinBasedControls: 0, primaryControls: 0, secondaryControls: 0,
    eptVpidCapability: 0, svmCPUID: true, svmFeaturesEDX: svmEDX, svmASIDCount: 1)
  #expect(!oneASID.mandatoryComplete)
  for bit in [0, 13] {
    let lacking = X64HypervisorEvidence(
      vmxCPUID: false, pinBasedControls: 0, primaryControls: 0, secondaryControls: 0,
      eptVpidCapability: 0, svmCPUID: true, svmFeaturesEDX: svmEDX ^ (UInt64(1) << UInt64(bit)),
      svmASIDCount: 16
    )
    #expect(!lacking.mandatoryComplete)
  }
}

@Test func xsaveAndSelfSnoopDecodeOnlyTheirExactCpuidBits() {
  var snapshot = [UInt64](repeating: 0, count: 32)
  snapshot[0] = 13
  snapshot[4] = 0x80000007
  func read(_ words: [UInt64]) -> X64TargetFeatures {
    words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }

  #expect(!read(snapshot).xsave && !read(snapshot).selfSnoop)
  snapshot[10] = UInt64(1) << 26
  #expect(read(snapshot).xsave && !read(snapshot).selfSnoop)
  snapshot[11] = UInt64(1) << 27
  #expect(read(snapshot).xsave && read(snapshot).selfSnoop)
  snapshot[10] = 0
  #expect(!read(snapshot).xsave && read(snapshot).selfSnoop)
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

@Test func machineWideAdmissionIntersectsOptionalFactsAndVirtualizationEvidence() throws {
  func controlMSR(_ allowedOnes: [Int]) -> UInt64 {
    var result: UInt64 = 0
    for bit in allowedOnes { result |= UInt64(1) << UInt64(32 + bit) }
    return result
  }
  let pin = controlMSR([7]), primary = controlMSR([31]), secondary = controlMSR([1, 7])
  let eptCap = (UInt64(1) << 6) | (UInt64(1) << 14)
  func vmx(_ complete: Bool = true, invalidation: UInt64 = 0) -> X64HypervisorEvidence {
    X64HypervisorEvidence(
      vmxCPUID: true,
      pinBasedControls: complete ? pin : 0,
      primaryControls: complete ? primary : 0,
      secondaryControls: complete ? secondary : 0,
      eptVpidCapability: complete ? eptCap | invalidation : 0,
      svmCPUID: false, svmFeaturesEDX: 0, svmASIDCount: 0)
  }
  func svm(
    _ complete: Bool = true, flushByASID: Bool = false, asidCount: UInt32 = 16
  ) -> X64HypervisorEvidence {
    X64HypervisorEvidence(
      vmxCPUID: false, pinBasedControls: 0, primaryControls: 0, secondaryControls: 0,
      eptVpidCapability: 0, svmCPUID: true,
      svmFeaturesEDX: complete
        ? UInt64(1) | (UInt64(1) << 13) | (flushByASID ? UInt64(1) << 6 : 0) : 0,
      svmASIDCount: complete ? asidCount : 0)
  }
  func target(
    pks: Bool, la57: Bool, ibpb: Bool, dropX2APIC: Bool = false,
    physical: UInt8 = 46, linear: UInt8 = 57
  ) -> X64TargetFeatures {
    var snapshot = [UInt64](repeating: 0, count: 40)
    snapshot[0] = 13
    snapshot[4] = 0x80000008
    snapshot[36] = UInt64(physical) | UInt64(linear) << 8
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

  let firstInvalidation = X64EPTInvalidationCapabilities.instructionBit
    | X64EPTInvalidationCapabilities.singleContextBit
    | X64VPIDInvalidationCapabilities.instructionBit
    | X64VPIDInvalidationCapabilities.singleContextBit
  let secondInvalidation = X64EPTInvalidationCapabilities.instructionBit
    | X64EPTInvalidationCapabilities.allContextsBit
    | X64VPIDInvalidationCapabilities.instructionBit
    | X64VPIDInvalidationCapabilities.allContextsBit
  let first = X64CPUFeatureEvidence(
    target: target(pks: true, la57: true, ibpb: true),
    hypervisor: vmx(invalidation: firstInvalidation))
  let second = X64CPUFeatureEvidence(
    target: target(pks: false, la57: true, ibpb: true),
    hypervisor: vmx(invalidation: secondInvalidation))
  var machine = X64ProcessorSetFeatures()
  machine.insert(first)
  #expect(machine.featureIsMachineWide(.supervisorProtectionKeys))
  machine.insert(second)

  #expect(machine.cpuCount == 2)
  #expect(machine.supportsTarwin)
  #expect(machine.machineWideHypervisorInterface)
  let machineEPT = try #require(machine.machineWideEPTInvalidationCapabilities)
  #expect(machineEPT.instruction)
  #expect(!machineEPT.singleContext)
  #expect(!machineEPT.allContexts)
  let machineVPID = try #require(machine.machineWideVPIDInvalidationCapabilities)
  #expect(machineVPID.instruction)
  #expect(!machineVPID.supports(.singleContext))
  #expect(!machineVPID.supports(.allContexts))
  let eptp = UInt64(0x1_0000_0000) | 0x1e
  #expect(x64EPTShootdown(.context(eptp: eptp), machine: machine) == nil)
  #expect(x64VPIDShootdown(.context(vpid: 7), machine: machine, la57: true) == nil)

  var uniformVMX = X64ProcessorSetFeatures()
  uniformVMX.insert(first)
  uniformVMX.insert(first)
  let admittedEPT = try #require(x64EPTShootdown(.context(eptp: eptp), machine: uniformVMX))
  #expect(admittedEPT.invalidation == .context(eptp: eptp))
  #expect(admittedEPT.physicalBits == 46)
  let admittedVPID = try #require(
    x64VPIDShootdown(.context(vpid: 7), machine: uniformVMX, la57: true))
  #expect(admittedVPID.invalidation == .context(vpid: 7))
  let broadenedVPID = try #require(
    x64VPIDShootdown(.address(vpid: 7, va: 0x12345), machine: uniformVMX, la57: true))
  #expect(broadenedVPID.invalidation == .fallbackSingleContext(vpid: 7))
  #expect(
    x64VPIDShootdown(
      .address(vpid: 7, va: UInt64(1) << 47), machine: uniformVMX, la57: false) == nil)
  #expect(machine.minimumPhysicalAddressBits == 46)
  #expect(machine.minimumLinearAddressBits == 57)
  #expect(machine.machineWideAddressWidths
    == X64ProcessorAddressWidths(physicalAddressBits: 46, linearAddressBits: 57))
  #expect(machine.admitsMachineWidePagingMode(la57: false))
  #expect(machine.admitsMachineWidePagingMode(la57: true))
  #expect(!machine.featureIsMachineWide(.supervisorProtectionKeys))
  #expect(machine.featureIsMachineWide(.la57))
  #expect(machine.featureIsMachineWide(.indirectBranchPredictionBarrier))

  var mixed = X64ProcessorSetFeatures()
  mixed.insert(first)
  mixed.insert(X64CPUFeatureEvidence(target: target(pks: true, la57: true, ibpb: true), hypervisor: svm()))
  #expect(mixed.supportsTarwin)
  #expect(!mixed.machineWideHypervisorInterface)
  #expect(mixed.machineWideEPTInvalidationCapabilities == nil)
  #expect(mixed.machineWideVPIDInvalidationCapabilities == nil)
  #expect(mixed.machineWideSVMTLBFlushCapabilities == nil)
  #expect(mixed.machineWideSVMASIDCount == nil)

  var svmMachine = X64ProcessorSetFeatures()
  svmMachine.insert(X64CPUFeatureEvidence(
    target: target(pks: true, la57: true, ibpb: true), hypervisor: svm(flushByASID: true)))
  svmMachine.insert(X64CPUFeatureEvidence(
    target: target(pks: true, la57: true, ibpb: true), hypervisor: svm(asidCount: 8)))
  #expect(svmMachine.machineWideHypervisorInterface)
  #expect(svmMachine.machineWideSVMASIDCount == 8)
  #expect(X64SVMASIDPool(machine: svmMachine, processor: 0)?.count == 8)
  #expect(X64SVMASIDPool(machine: mixed, processor: 0) == nil)
  let svmFlush = try #require(svmMachine.machineWideSVMTLBFlushCapabilities)
  #expect(!svmFlush.flushByASID)
  #expect(x64SVMTLBFlush(.currentASID, machine: svmMachine) == .fallbackAllASIDs)
  #expect(x64SVMTLBFlush(.currentASID, machine: mixed) == nil)

  var selectiveSVMMachine = X64ProcessorSetFeatures()
  selectiveSVMMachine.insert(X64CPUFeatureEvidence(
    target: target(pks: true, la57: true, ibpb: true), hypervisor: svm(flushByASID: true)))
  selectiveSVMMachine.insert(X64CPUFeatureEvidence(
    target: target(pks: true, la57: true, ibpb: true), hypervisor: svm(flushByASID: true)))
  #expect(selectiveSVMMachine.machineWideSVMTLBFlushCapabilities?.flushByASID == true)
  #expect(x64SVMTLBFlush(.currentASID, machine: selectiveSVMMachine) == .currentASID)
  #expect(
    x64SVMTLBFlush(.currentASIDNonGlobal, machine: selectiveSVMMachine)
      == .currentASIDNonGlobal)

  var deficient = X64ProcessorSetFeatures()
  deficient.insert(first)
  deficient.insert(X64CPUFeatureEvidence(
    target: target(pks: true, la57: true, ibpb: true, dropX2APIC: true), hypervisor: vmx()))
  #expect(!deficient.supportsTarwin)

  var insufficientASIDs = X64ProcessorSetFeatures()
  insufficientASIDs.insert(X64CPUFeatureEvidence(
    target: target(pks: true, la57: true, ibpb: true), hypervisor: svm(asidCount: 1)))
  #expect(!insufficientASIDs.supportsTarwin)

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
    eptVpidCapability: 0, svmCPUID: false, svmFeaturesEDX: 0, svmASIDCount: 0)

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

@Test func addressWidthEvidenceDecodesExactRowsAndRefusesMalformedWidths() {
  func snapshot(_ row: UInt64?, count: Int = 40, extendedMaximum: UInt64 = 0x80000008)
    -> X64TargetFeatures
  {
    var words = [UInt64](repeating: 0, count: count)
    words[0] = 13
    words[4] = extendedMaximum
    if let row, count > 36 { words[36] = row }
    return words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }

  let measured = snapshot(46 | 48 << 8)
  #expect(measured.addressWidthEvidence
    == .measured(X64ProcessorAddressWidths(physicalAddressBits: 46, linearAddressBits: 48)!))
  #expect(measured.physicalAddressBits == 46)
  #expect(measured.linearAddressBits == 48)

  #expect(snapshot(nil, count: 36).addressWidthEvidence == .absent)
  #expect(snapshot(nil, extendedMaximum: 0x80000007).addressWidthEvidence == .absent)
  #expect(snapshot(31 | 48 << 8).addressWidthEvidence
    == .malformed(physicalAddressBits: 31, linearAddressBits: 48))
  #expect(snapshot(46 | 49 << 8).addressWidthEvidence
    == .malformed(physicalAddressBits: 46, linearAddressBits: 49))
  #expect(snapshot((UInt64(1) << 16) | 46 | 48 << 8).addressWidthEvidence
    == .malformed(physicalAddressBits: 46, linearAddressBits: 48))
  #expect(snapshot((UInt64(1) << 32) | 46 | 48 << 8).addressWidthEvidence
    == .malformed(physicalAddressBits: 46, linearAddressBits: 48))
  #expect(snapshot(nil).addressWidthEvidence
    == .malformed(physicalAddressBits: 0, linearAddressBits: 0))
}

@Test func machineWideAddressWidthsNarrowAndPagingModesRemainExact() {
  func controlMSR(_ allowedOnes: [Int]) -> UInt64 {
    var result: UInt64 = 0
    for bit in allowedOnes { result |= UInt64(1) << UInt64(32 + bit) }
    return result
  }
  let hypervisor = X64HypervisorEvidence(
    vmxCPUID: true,
    pinBasedControls: controlMSR([7]), primaryControls: controlMSR([31]),
    secondaryControls: controlMSR([1, 7]), eptVpidCapability: (1 << 6) | (1 << 14),
    svmCPUID: false, svmFeaturesEDX: 0, svmASIDCount: 0)

  func target(physical: UInt8, linear: UInt8, la57: Bool, includeWidths: Bool = true) -> X64TargetFeatures {
    var words = [UInt64](repeating: 0, count: includeWidths ? 40 : 32)
    words[0] = 13
    words[4] = includeWidths ? 0x80000008 : 0x80000007
    let required = [
      (10, [0, 1, 5, 9, 12, 13, 19, 20, 21, 22, 23, 24, 25, 26, 28, 29, 30]),
      (11, [4, 5, 9, 16]),
      (13, [3, 5, 7, 8, 9, 18, 20]), (14, [2, 7, 9, 10]), (15, [20]),
      (18, [0, 5]), (23, [8]), (24, [0, 1, 2]),
    ]
    for (row, bits) in required {
      for bit in bits { words[row] |= UInt64(1) << UInt64(bit) }
    }
    if la57 { words[14] |= UInt64(1) << 16 }
    if includeWidths { words[36] = UInt64(physical) | UInt64(linear) << 8 }
    return words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }
  func evidence(_ target: X64TargetFeatures) -> X64CPUFeatureEvidence {
    X64CPUFeatureEvidence(target: target, hypervisor: hypervisor)
  }

  var machine = X64ProcessorSetFeatures()
  machine.insert(evidence(target(physical: 52, linear: 57, la57: true)))
  machine.insert(evidence(target(physical: 46, linear: 48, la57: false)))
  #expect(machine.supportsTarwin)
  #expect(machine.machineWideAddressWidths
    == X64ProcessorAddressWidths(physicalAddressBits: 46, linearAddressBits: 48))
  #expect(machine.admitsMachineWidePagingMode(la57: false))
  #expect(!machine.admitsMachineWidePagingMode(la57: true))

  var la57Machine = X64ProcessorSetFeatures()
  la57Machine.insert(evidence(target(physical: 52, linear: 57, la57: true)))
  la57Machine.insert(evidence(target(physical: 48, linear: 57, la57: true)))
  #expect(la57Machine.admitsMachineWidePagingMode(la57: true))

  var widthless = X64ProcessorSetFeatures()
  widthless.insert(evidence(target(physical: 52, linear: 57, la57: true)))
  widthless.insert(evidence(target(physical: 52, linear: 57, la57: true, includeWidths: false)))
  #expect(!widthless.supportsTarwin)
  #expect(widthless.machineWideAddressWidths == nil)
}

@Test func machineWidthReductionIsConstantCostAtProcessorScale() {
  func controlMSR(_ allowedOnes: [Int]) -> UInt64 {
    var result: UInt64 = 0
    for bit in allowedOnes { result |= UInt64(1) << UInt64(32 + bit) }
    return result
  }
  let hypervisor = X64HypervisorEvidence(
    vmxCPUID: true,
    pinBasedControls: controlMSR([7]), primaryControls: controlMSR([31]),
    secondaryControls: controlMSR([1, 7]), eptVpidCapability: (1 << 6) | (1 << 14),
    svmCPUID: false, svmFeaturesEDX: 0, svmASIDCount: 0)
  var words = [UInt64](repeating: 0, count: x64RuntimeFeatureSnapshotWordCount)
  words[0] = 13
  words[4] = 0x80000008
  words[44] = 46 | 57 << 8
  let target = words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  let evidence = X64CPUFeatureEvidence(target: target, hypervisor: hypervisor)
  var machine = X64ProcessorSetFeatures()
  let start = ContinuousClock.now
  for _ in 0..<100_000 { machine.insert(evidence) }
  let elapsed = ContinuousClock.now - start
  #expect(machine.cpuCount == 100_000)
  #expect(machine.minimumPhysicalAddressBits == 46)
  print("x64 processor width reduction: 100000 insertions in \(elapsed)")
}

@Test func modernRuntimeSnapshotDecodesOptionalRowsWidthsAndCoverage() {
  var base = [UInt64](repeating: 0, count: x64RuntimeFeatureSnapshotWordCount)
  base[0] = 0x24
  base[4] = 0x80000008
  base[12] = 1 // CPUID.7:0 EAX: subleaf 1 is implemented.
  base[13] = (UInt64(1) << 16) | (UInt64(1) << 17) | (UInt64(1) << 21)
    | (UInt64(1) << 28) | (UInt64(1) << 30) | (UInt64(1) << 31)
  base[14] = (UInt64(1) << 1) | (UInt64(1) << 6) | (UInt64(1) << 11)
    | (UInt64(1) << 12) | (UInt64(1) << 14)
  base[15] = (UInt64(1) << 22) | (UInt64(1) << 23) | (UInt64(1) << 24) | (UInt64(1) << 25)
  base[24] = x64XSaveEagerAVX512Mask | x64XSaveAMXComponentMask | x64XSaveAPXComponentMask
  base[32] = (UInt64(1) << 5) | (UInt64(1) << 6) | (UInt64(1) << 17) | (UInt64(1) << 26)
  base[35] = (UInt64(1) << 19) | (UInt64(1) << 21)
  base[37] = 2 | (UInt64(1) << 16) | (UInt64(1) << 17) | (UInt64(1) << 18)
  base[44] = 46 | 57 << 8
  base[45] = UInt64(1) << 12
  base[48] = UInt64(1) << 4

  func read(_ words: [UInt64]) -> X64TargetFeatures? {
    words.withUnsafeBufferPointer { X64TargetFeatures($0) }
  }

  let full = read(base)!
  #expect(full.addressWidthEvidence
    == .measured(X64ProcessorAddressWidths(physicalAddressBits: 46, linearAddressBits: 57)!))
  #expect(full.indirectBranchPredictionBarrier)
  #expect(full.optionalMachineFeatures.apx.usableEagerState)
  #expect(full.optionalMachineFeatures.amx.usableLazyAMX)
  #expect(full.optionalMachineFeatures.tesseraAVX102PublicationClosure)
  #expect(full.optionalFeatures.contains(.linearAddressSpaceSeparation))
  #expect(full.optionalFeatures.contains(.flexibleReturnAndEventDelivery))
  #expect(full.optionalFeatures.contains(.linearAddressMasking))

  // Tarboot's stable 44-word contract carries APX/AVX10 rows but neither the
  // runtime width row nor XFD. The decoder treats those as absent evidence,
  // conservatively refusing lazy AMX without erasing the rows it does have.
  let boot = read(Array(base.prefix(x64BootProcessorFeatureSnapshotWordCount)))!
  #expect(boot.addressWidthEvidence == .absent)
  #expect(boot.optionalMachineFeatures.apx.usableEagerState)
  #expect(boot.optionalMachineFeatures.tesseraAVX102PublicationClosure)
  #expect(!boot.optionalMachineFeatures.amx.usableLazyAMX)

  let widthOnly = read(Array(base.prefix(48)))!
  #expect(widthOnly.addressWidthEvidence.widths?.linearAddressBits == 57)
  #expect(!widthOnly.optionalMachineFeatures.amx.usableLazyAMX)

  // A count between recognized layouts is ambiguous evidence, not a reason
  // to guess which row moved.
  #expect(read(Array(base.prefix(45))) == nil)
  #expect(read(Array(base.prefix(51))) == nil)
  var nonzeroReserved = base
  nonzeroReserved[42] = 1
  #expect(read(nonzeroReserved) == nil)
  nonzeroReserved[42] = 0
  nonzeroReserved[43] = 1
  #expect(read(nonzeroReserved) == nil)

  // Leaf coverage is architectural evidence. Nonzero bytes in an uncovered
  // row cannot manufacture APX, AVX10, LASS or FRED.
  var uncoveredSubleaf = base
  uncoveredSubleaf[12] = 0
  let noSubleaf = read(uncoveredSubleaf)!
  #expect(!noSubleaf.optionalMachineFeatures.apx.foundation)
  #expect(!noSubleaf.optionalMachineFeatures.avx10.usableInstructions)
  #expect(!noSubleaf.optionalFeatures.contains(.linearAddressSpaceSeparation))
  #expect(!noSubleaf.optionalFeatures.contains(.flexibleReturnAndEventDelivery))
  #expect(!noSubleaf.optionalFeatures.contains(.linearAddressMasking))

  var uncoveredLeaf24 = base
  uncoveredLeaf24[0] = 0x13
  #expect(!read(uncoveredLeaf24)!.optionalMachineFeatures.avx10.usableInstructions)

  var malformedWidth = base
  malformedWidth[44] |= UInt64(1) << 16
  #expect(read(malformedWidth)!.addressWidthEvidence
    == .malformed(physicalAddressBits: 46, linearAddressBits: 57))
}

@Test func processorSetIntersectsRuntimeOptionalMachineEvidenceExactly() {
  func controlMSR(_ allowedOnes: [Int]) -> UInt64 {
    var result: UInt64 = 0
    for bit in allowedOnes { result |= UInt64(1) << UInt64(32 + bit) }
    return result
  }
  let hypervisor = X64HypervisorEvidence(
    vmxCPUID: true,
    pinBasedControls: controlMSR([7]), primaryControls: controlMSR([31]),
    secondaryControls: controlMSR([1, 7]), eptVpidCapability: (1 << 6) | (1 << 14),
    svmCPUID: false, svmFeaturesEDX: 0, svmASIDCount: 0)

  func target(apxState: Bool, avx10Version: UInt64, fred: Bool, lam: Bool = true) -> X64TargetFeatures {
    var words = [UInt64](repeating: 0, count: x64RuntimeFeatureSnapshotWordCount)
    words[0] = 0x24
    words[4] = 0x80000008
    words[12] = 1
    words[44] = 46 | 48 << 8
    let required = [
      (10, [0, 1, 5, 9, 12, 13, 19, 20, 21, 22, 23, 24, 25, 26, 28, 29, 30]),
      (11, [4, 5, 9, 16]),
      (13, [3, 5, 7, 8, 9, 18, 20]), (14, [2, 7, 9, 10]), (15, [20]),
      (18, [0, 5]), (23, [8]), (24, [0, 1, 2]),
    ]
    for (row, bits) in required {
      for bit in bits { words[row] |= UInt64(1) << UInt64(bit) }
    }
    words[13] |= (UInt64(1) << 16) | (UInt64(1) << 17) | (UInt64(1) << 21)
      | (UInt64(1) << 28) | (UInt64(1) << 30) | (UInt64(1) << 31)
    words[14] |= (UInt64(1) << 1) | (UInt64(1) << 6) | (UInt64(1) << 11)
      | (UInt64(1) << 12) | (UInt64(1) << 14)
    words[15] |= (UInt64(1) << 22) | (UInt64(1) << 23) | (UInt64(1) << 24) | (UInt64(1) << 25)
    var xsave = x64XSaveEagerAVX512Mask | x64XSaveAMXComponentMask | x64XSaveAPXComponentMask
    if !apxState { xsave &= ~x64XSaveAPXComponentMask }
    words[24] |= xsave
    words[32] = (UInt64(1) << 5) | (UInt64(1) << 6) | (fred ? UInt64(1) << 17 : 0)
      | (lam ? UInt64(1) << 26 : 0)
    words[35] = (UInt64(1) << 19) | (UInt64(1) << 21)
    words[37] = avx10Version | (UInt64(1) << 16) | (UInt64(1) << 17) | (UInt64(1) << 18)
    words[48] = UInt64(1) << 4
    return words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }
  func evidence(_ target: X64TargetFeatures) -> X64CPUFeatureEvidence {
    X64CPUFeatureEvidence(target: target, hypervisor: hypervisor)
  }

  var machine = X64ProcessorSetFeatures()
  machine.insert(evidence(target(apxState: true, avx10Version: 3, fred: true)))
  #expect(machine.usableAPXEagerStateOnEveryCPU)
  #expect(machine.usableLazyAMXOnEveryCPU)
  #expect(machine.tesseraAVX102PublicationClosureOnEveryCPU)
  #expect(machine.featureIsMachineWide(.flexibleReturnAndEventDelivery))
  #expect(machine.featureIsMachineWide(.linearAddressMasking))

  machine.insert(evidence(target(apxState: false, avx10Version: 1, fred: false, lam: false)))
  #expect(machine.supportsTarwin)
  #expect(!machine.usableAPXEagerStateOnEveryCPU)
  #expect(!machine.tesseraAVX102PublicationClosureOnEveryCPU)
  #expect(!machine.featureIsMachineWide(.flexibleReturnAndEventDelivery))
  #expect(!machine.featureIsMachineWide(.linearAddressMasking))
  #expect(machine.machineWideOptionalMachineFeatures?.amx.usableLazyAMX == true)
  #expect(machine.machineWideOptionalMachineFeatures?.lass == true)
}

@Test func runtimeSnapshotDecodeIsConstantCostAtProcessorScale() {
  var words = [UInt64](repeating: 0, count: x64RuntimeFeatureSnapshotWordCount)
  words[0] = 0x24
  words[4] = 0x80000008
  words[12] = 1
  words[24] = x64XSaveAPXComponentMask
  words[35] = UInt64(1) << 21
  words[44] = 46 | 48 << 8

  var decoded = 0
  let start = ContinuousClock.now
  for _ in 0..<100_000 {
    let target = words.withUnsafeBufferPointer { X64TargetFeatures($0) }
    if target?.optionalMachineFeatures.apx.usableEagerState == true { decoded += 1 }
  }
  let elapsed = ContinuousClock.now - start
  #expect(decoded == 100_000)
  print("x64 runtime feature snapshot decode: 100000 decodes in \(elapsed)")
}

@Test func totalMemoryEncryptionEvidenceIntersectsAcrossProcessors() {
  func controlMSR(_ allowedOnes: [Int]) -> UInt64 {
    var result: UInt64 = 0
    for bit in allowedOnes { result |= UInt64(1) << UInt64(32 + bit) }
    return result
  }
  func target(tme: Bool, selfSnoop: Bool = false, movdir64b: Bool = false, vmxInstruction: Bool = true) -> X64TargetFeatures {
    var words = [UInt64](repeating: 0, count: x64RuntimeFeatureSnapshotWordCount)
    words[0] = 13
    words[4] = 0x80000008
    words[44] = 46 | 48 << 8
    let required = [
      (10, [0, 1, 5, 9, 12, 13, 19, 20, 21, 22, 23, 24, 25, 26, 28, 29, 30]),
      (11, [4, 5, 9, 16]),
      (13, [3, 5, 7, 8, 9, 18, 20]), (14, [2, 7, 9, 10]), (15, [20]),
      (18, [0, 5]), (23, [8]), (24, [0, 1, 2]),
    ]
    for (row, bits) in required {
      for bit in bits { words[row] |= UInt64(1) << UInt64(bit) }
    }
    if !vmxInstruction { words[10] &= ~(UInt64(1) << 5) }
    if selfSnoop { words[11] |= UInt64(1) << 27 }
    if tme { words[14] |= X64IntelTMEProcessorFeature.cpuid7ECXBit }
    if movdir64b { words[14] |= UInt64(1) << 28 }
    return words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }
  let hypervisor = X64HypervisorEvidence(
    vmxCPUID: true,
    pinBasedControls: controlMSR([7]), primaryControls: controlMSR([31]),
    secondaryControls: controlMSR([1, 7]), eptVpidCapability: (1 << 6) | (1 << 14),
    svmCPUID: false, svmFeaturesEDX: 0, svmASIDCount: 0)
  let withTME = target(tme: true)
  #expect(withTME.totalMemoryEncryption)
  #expect(withTME.optionalFeatures.contains(.totalMemoryEncryption))
  #expect(!target(tme: false).totalMemoryEncryption)

  var machine = X64ProcessorSetFeatures()
  machine.insert(X64CPUFeatureEvidence(target: withTME, hypervisor: hypervisor))
  #expect(machine.featureIsMachineWide(.totalMemoryEncryption))
  machine.insert(X64CPUFeatureEvidence(target: target(tme: false), hypervisor: hypervisor))
  #expect(!machine.featureIsMachineWide(.totalMemoryEncryption))

  var tdxMachine = X64ProcessorSetFeatures()
  tdxMachine.insert(X64CPUFeatureEvidence(
    target: target(tme: true, selfSnoop: true, movdir64b: true), hypervisor: hypervisor))
  #expect(tdxMachine.tdxHostProcessorPrerequisitesOnEveryCPU)
  tdxMachine.insert(X64CPUFeatureEvidence(
    target: target(tme: true, selfSnoop: true, movdir64b: false), hypervisor: hypervisor))
  #expect(!tdxMachine.tdxHostProcessorPrerequisitesOnEveryCPU)

  var noSelfSnoop = X64ProcessorSetFeatures()
  noSelfSnoop.insert(X64CPUFeatureEvidence(
    target: target(tme: true, selfSnoop: false, movdir64b: true), hypervisor: hypervisor))
  #expect(!noSelfSnoop.tdxHostProcessorPrerequisitesOnEveryCPU)
  var noTME = X64ProcessorSetFeatures()
  noTME.insert(X64CPUFeatureEvidence(
    target: target(tme: false, selfSnoop: true, movdir64b: true), hypervisor: hypervisor))
  #expect(!noTME.tdxHostProcessorPrerequisitesOnEveryCPU)
  var noVMX = X64ProcessorSetFeatures()
  noVMX.insert(X64CPUFeatureEvidence(
    target: target(tme: true, selfSnoop: true, movdir64b: true, vmxInstruction: false),
    hypervisor: X64HypervisorEvidence(
      vmxCPUID: false,
      pinBasedControls: controlMSR([7]), primaryControls: controlMSR([31]),
      secondaryControls: controlMSR([1, 7]), eptVpidCapability: 0,
      svmCPUID: true, svmFeaturesEDX: 1 | (1 << 13), svmASIDCount: 2)))
  #expect(noVMX.supportsTarwin)
  #expect(!noVMX.tdxHostProcessorPrerequisitesOnEveryCPU)
}
