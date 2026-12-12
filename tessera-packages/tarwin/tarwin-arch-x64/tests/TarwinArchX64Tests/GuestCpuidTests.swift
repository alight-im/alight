import Testing

@testable import TarwinArchX64

private func result(_ eax: UInt32, _ ebx: UInt32, _ ecx: UInt32, _ edx: UInt32)
  -> X64CpuidResult
{
  X64CpuidResult(eax, ebx, ecx, edx)
}

private func syntheticHost(
  leaf: UInt32, subleaf: UInt32,
  avx10Version: UInt32 = 1, avx10Lengths: UInt32 = 1 << 16,
  legacyAVX512: Bool = true, xsave: Bool = true
) -> X64CpuidResult {
  switch (leaf, subleaf) {
  case (0, _):
    return result(0x24, 0x756e_6547, 0x6c65_746e, 0x4965_6e69)
  case (1, _):
    var ecx = UInt32.max
    if !xsave { ecx &= ~UInt32(1 << 26) }
    return result(0x0001_06a2, 0xaa55_5678, ecx, UInt32.max)
  case (2, _):
    return result(0x7603_0301, 0x00f0_b5ff, 0, 0x00c3_0000)
  case (4, _):
    return result(1 | 0x3f << 26 | 0x3ff, 0x01c0_003f, 0x3f, 0)
  case (6, _):
    return result(UInt32.max, UInt32.max, UInt32.max, UInt32.max)
  case (7, 0):
    var ebx = UInt32(1 << 3 | 1 << 5 | 1 << 8 | 1 << 29)
    if legacyAVX512 { ebx |= 1 << 16 }
    return result(1, ebx, UInt32.max, UInt32.max)
  case (7, 1):
    return result(UInt32.max, UInt32.max, UInt32.max, UInt32.max)
  case (0xd, 0):
    return result(0xe7, 111, 222, 0)
  case (0xd, 1):
    return result(7, 333, UInt32.max, UInt32.max)
  case (0xd, 2):
    return result(256, 1024, 2, 0)
  case (0xd, 5):
    return result(64, 1280, 2, 0)
  case (0xd, 6):
    return result(512, 1344, 2, 0)
  case (0xd, 7):
    return result(1024, 1856, 2, 0)
  case (0x15, _), (0x16, _):
    return result(11, 22, 33, 44)
  case (0x24, 0):
    return result(UInt32.max, avx10Version | avx10Lengths, UInt32.max, UInt32.max)
  case (0x8000_0000, _):
    return result(0x8000_0008, UInt32.max, UInt32.max, UInt32.max)
  case (0x8000_0001, _):
    return result(UInt32.max, UInt32.max, UInt32.max, UInt32.max)
  case (0x8000_0002, _), (0x8000_0003, _), (0x8000_0004, _), (0x8000_0006, _):
    return result(0x1111_1111, 0x2222_2222, 0x3333_3333, 0x4444_4444)
  case (0x8000_0007, _):
    return result(UInt32.max, UInt32.max, UInt32.max, 1 << 8)
  default:
    return .zero
  }
}

private func fullHost(leaf: UInt32, subleaf: UInt32) -> X64CpuidResult {
  syntheticHost(leaf: leaf, subleaf: subleaf)
}

private func policy(
  cpuCount: UInt32 = 4, apicIdentifier: UInt32 = 0xabcd, cr4Allowed: UInt64 = 0,
  rdtscp: Bool = true, invpcid: Bool = true, features: X64GuestFeatures = .all
) -> X64GuestCpuid {
  X64GuestCpuid(
    cpuCount: cpuCount, apicIdentifier: apicIdentifier, physicalBits: 39,
    cr4Allowed: cr4Allowed, rdtscp: rdtscp, invpcid: invpcid, features: features)
}

private let controlBits: UInt64 = 1 << 11 | 1 << 16 | 1 << 17 | 1 << 18 | 1 << 20 | 1 << 21

@Test func featureWordsDependenciesAndAdmissionAreExact() {
  #expect(X64GuestFeatures(word: 0) == X64GuestFeatures(rawValue: 0))
  #expect(X64GuestFeatures(word: X64GuestFeatures.sse4.rawValue) != nil)
  #expect(X64GuestFeatures(word: X64GuestFeatures.aes.rawValue) != nil)
  #expect(X64GuestFeatures(word: X64GuestFeatures.sha.rawValue) != nil)
  #expect(X64GuestFeatures(word: X64GuestFeatures.avx.rawValue) != nil)
  #expect(X64GuestFeatures(word: X64GuestFeatures.avx2.rawValue) == nil)
  #expect(X64GuestFeatures(word: X64GuestFeatures.avx512.rawValue) == nil)
  #expect(
    X64GuestFeatures(
      word: X64GuestFeatures.avx.rawValue | X64GuestFeatures.avx2.rawValue) != nil)
  #expect(
    X64GuestFeatures(
      word: X64GuestFeatures.avx2.rawValue | X64GuestFeatures.avx512.rawValue) == nil)
  #expect(X64GuestFeatures(word: X64GuestFeatures.all.rawValue) == .all)
  #expect(X64GuestFeatures(word: X64GuestFeatures.all.rawValue | 1 << 63) == nil)

  let host = X64GuestFeatures(rawValue: X64GuestFeatures.sse4.rawValue)
  #expect(X64GuestFeatures.admit(word: 0, host: host) == .admitted(X64GuestFeatures(rawValue: 0)))
  #expect(
    X64GuestFeatures.admit(word: X64GuestFeatures.sse4.rawValue, host: host)
      == .admitted(.sse4))
  #expect(
    X64GuestFeatures.admit(word: X64GuestFeatures.aes.rawValue, host: host)
      == .featureUnavailable)
  #expect(X64GuestFeatures.admit(word: 1 << 62, host: .all) == .invalid)
}

@Test func hostFeatureInferenceUsesStateAndCoherentAVX10Evidence() {
  #expect(X64GuestFeatures.host(fullHost) == .all)

  let noXSave: (UInt32, UInt32) -> X64CpuidResult = { leaf, subleaf in
    syntheticHost(leaf: leaf, subleaf: subleaf, xsave: false)
  }
  #expect(
    X64GuestFeatures.host(noXSave)
      == X64GuestFeatures(
        rawValue: X64GuestFeatures.sse4.rawValue | X64GuestFeatures.aes.rawValue
          | X64GuestFeatures.sha.rawValue))

  let avx10Only: (UInt32, UInt32) -> X64CpuidResult = { leaf, subleaf in
    syntheticHost(leaf: leaf, subleaf: subleaf, legacyAVX512: false)
  }
  #expect(X64GuestFeatures.host(avx10Only).contains(.avx512))

  let incoherentVersion: (UInt32, UInt32) -> X64CpuidResult = { leaf, subleaf in
    syntheticHost(leaf: leaf, subleaf: subleaf, avx10Version: 0, legacyAVX512: false)
  }
  #expect(!X64GuestFeatures.host(incoherentVersion).contains(.avx512))

  let incoherentLengths: (UInt32, UInt32) -> X64CpuidResult = { leaf, subleaf in
    syntheticHost(leaf: leaf, subleaf: subleaf, avx10Lengths: 0, legacyAVX512: false)
  }
  #expect(!X64GuestFeatures.host(incoherentLengths).contains(.avx512))
}

@Test func featureWithholdingMasksWholeGroupsExactly() {
  let none = X64GuestFeatures(rawValue: 0)
  #expect(none.withheldExtendedState == 0xe4)
  let leaf1 = none.withheld(leaf: 1, subleaf: 0)
  #expect(
    leaf1.ecx
      == (1 << 0 | 1 << 9 | 1 << 13 | 1 << 19 | 1 << 20 | 1 << 23)
        | (1 << 1 | 1 << 25) | (1 << 12 | 1 << 28 | 1 << 29) | (1 << 22))
  let leaf7 = none.withheld(leaf: 7, subleaf: 0)
  #expect(leaf7.ebx & (1 << 3 | 1 << 5 | 1 << 8) == (1 << 3 | 1 << 5 | 1 << 8))
  #expect(leaf7.ebx & (1 << 29) == 1 << 29)
  #expect(leaf7.ebx & 0xdc00_0000 == 0xdc00_0000)
  #expect(leaf7.ecx & (1 << 9 | 1 << 10) == (1 << 9 | 1 << 10))
  #expect(X64GuestFeatures.all.withheld(leaf: 7, subleaf: 0) == .zero)
  #expect(X64GuestFeatures.all.withheldExtendedState == 0)
}

@Test func hypervisorLeavesUseTheExactContract() {
  let base = X64GuestHypervisorLeaves.cpuid(leaf: X64GuestHypervisorLeaves.base)
  #expect(base != nil)
  #expect(base?.0 == X64GuestHypervisorLeaves.compatibleBase + 1)
  #expect(base?.1 == 0x7772_6154)
  #expect(base?.2 == 0x6154_6e69)
  #expect(base?.3 == 0x6e69_7772)
  let compatible = X64GuestHypervisorLeaves.cpuid(
    leaf: X64GuestHypervisorLeaves.compatibleBase)
  #expect(compatible?.1 == 0x4b4d_564b)
  #expect(compatible?.2 == 0x564b_4d56)
  #expect(compatible?.3 == 0x4d)
  let features = X64GuestHypervisorLeaves.cpuid(
    leaf: X64GuestHypervisorLeaves.compatibleBase + 1)
  #expect(features?.0 == X64GuestHypervisorLeaves.features)
  #expect(features?.1 == 0)
  #expect(X64GuestHypervisorLeaves.cpuid(leaf: X64GuestHypervisorLeaves.base + 1)?.0 == 0)
  #expect(
    X64GuestHypervisorLeaves.cpuid(leaf: X64GuestHypervisorLeaves.compatibleBase + 0x100)
      == nil)
}

@Test func leafZeroOneAndMachineShapeAreFilteredExactly() {
  let p = policy(cr4Allowed: controlBits)
  let zero = p.answer(leaf: 0, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
  #expect(zero.eax == 0x24)
  #expect(zero.ebx == 0x756e_6547)

  let one = p.answer(leaf: 1, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
  #expect(one.ebx == 0xcd04_5678)
  #expect(one.ecx & (1 << 21 | 1 << 24 | 1 << 31) == (1 << 21 | 1 << 24 | 1 << 31))
  #expect(one.ecx & (1 << 27) == 0)
  #expect(one.ecx & (1 << 2 | 1 << 3 | 1 << 4 | 1 << 5 | 1 << 6 | 1 << 7) == 0)
  #expect(one.edx & (1 << 28) == 1 << 28)
  #expect(one.edx & (1 << 9) == 1 << 9)
  #expect(one.edx & (1 << 7 | 1 << 12 | 1 << 14 | 1 << 21 | 1 << 22 | 1 << 29 | 1 << 31) == 0)

  let osxsave = p.answer(leaf: 1, subleaf: 0, cr4: 1 << 18, xcr0: 1, host: fullHost)
  #expect(osxsave.ecx & (1 << 27) == 1 << 27)

  let oneCpu = policy(cpuCount: 1, cr4Allowed: controlBits).answer(
    leaf: 1, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
  #expect(oneCpu.edx & (1 << 28) == 0)

  let cache = p.answer(leaf: 4, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
  #expect(cache.eax == 3 << 26 | 0x3ff)
  #expect(p.answer(leaf: 6, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost) == result(4, 0, 0, 0))
}

@Test func leafSevenAndControlEvidenceAreFilteredExactly() {
  let p = policy(cr4Allowed: controlBits)
  let leaf70 = p.answer(leaf: 7, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
  #expect(leaf70.eax == 1)
  #expect(leaf70.ebx & (1 << 1 | 1 << 2 | 1 << 12 | 1 << 14 | 1 << 15 | 1 << 25) == 0)
  #expect(leaf70.ebx & (1 << 5 | 1 << 16) == (1 << 5 | 1 << 16))
  #expect(leaf70.ecx & (1 << 22) == 1 << 22)
  #expect(leaf70.ecx & (1 << 31) == 0)
  #expect(leaf70.edx & 0xfc00_0000 == 0)

  let noXSave = policy(cr4Allowed: controlBits & ~UInt64(1 << 18)).answer(
    leaf: 7, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
  #expect(noXSave.ebx & (1 << 5 | 1 << 16 | 1 << 17 | 1 << 21) == 0)
  #expect(noXSave.ecx & (1 << 1 | 1 << 6 | 1 << 9 | 1 << 10 | 1 << 11 | 1 << 12 | 1 << 14) == 0)

  let noRdtscp = policy(cr4Allowed: controlBits, rdtscp: false).answer(
    leaf: 7, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
  #expect(noRdtscp.ecx & (1 << 22) == 0)
  let noInvpcid = policy(cr4Allowed: controlBits, invpcid: false).answer(
    leaf: 7, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
  #expect(noInvpcid.ebx & (1 << 10) == 0)

  let vector = p.answer(leaf: 7, subleaf: 1, cr4: 0, xcr0: 1, host: fullHost)
  #expect(vector.eax == (1 << 4 | 1 << 5 | 1 << 23))
  #expect(vector.ebx == 0)
  #expect(vector.ecx == 0)
  #expect(vector.edx == (1 << 4 | 1 << 5 | 1 << 10 | 1 << 19))
  #expect(p.answer(leaf: 7, subleaf: 2, cr4: 0, xcr0: 1, host: fullHost) == .zero)
}

@Test func topologyLeavesDescribeOneThreadPerVCPUExactly() {
  let p = policy(cpuCount: 5, apicIdentifier: 0x1234, cr4Allowed: controlBits)
  for leaf in [UInt32(0xb), 0x1f] {
    #expect(
      p.answer(leaf: leaf, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
        == result(0, 1, 0x100, 0x1234))
    #expect(
      p.answer(leaf: leaf, subleaf: 1, cr4: 0, xcr0: 1, host: fullHost)
        == result(3, 5, 0x201, 0x1234))
    #expect(
      p.answer(leaf: leaf, subleaf: 7, cr4: 0, xcr0: 1, host: fullHost)
        == result(0, 0, 7, 0x1234))
  }
}

@Test func extendedStateControlAndLeafDAreMachineExact() {
  let p = policy(cr4Allowed: controlBits)
  #expect(p.extendedState(host: fullHost) == 0xe7)
  #expect(p.validExtendedControl(0xe7, host: fullHost))
  #expect(p.validExtendedControl(1, host: fullHost))
  #expect(!p.validExtendedControl(4, host: fullHost))
  #expect(!p.validExtendedControl(0xe0, host: fullHost))
  #expect(p.standardArea(0xe7, host: fullHost) == 2880)

  let noXSave = policy(cr4Allowed: controlBits & ~UInt64(1 << 18))
  #expect(noXSave.extendedState(host: fullHost) == 0)
  #expect(!noXSave.validExtendedControl(1, host: fullHost))

  let leaf0 = p.answer(leaf: 0xd, subleaf: 0, cr4: 0, xcr0: 7, host: fullHost)
  #expect(leaf0.eax == 0xe7)
  #expect(leaf0.ebx == 1280)
  #expect(leaf0.ecx == 2880)
  #expect(leaf0.edx == 0)
  let leaf1 = p.answer(leaf: 0xd, subleaf: 1, cr4: 0, xcr0: 7, host: fullHost)
  #expect(leaf1.eax == 7)
  #expect(leaf1.ebx == 832)
  #expect(leaf1.ecx == 0)
  #expect(leaf1.edx == 0)
  #expect(p.answer(leaf: 0xd, subleaf: 9, cr4: 0, xcr0: 7, host: fullHost) == .zero)
  #expect(noXSave.answer(leaf: 0xd, subleaf: 0, cr4: 0, xcr0: 7, host: fullHost) == .zero)
}

@Test func avx10LeafRequiresCoherentEvidenceAndAdmission() {
  let p = policy(cr4Allowed: controlBits)
  #expect(
    p.answer(leaf: 0x24, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
      == result(0, 1 | 1 << 16, 0, 0))
  #expect(p.answer(leaf: 0x24, subleaf: 1, cr4: 0, xcr0: 1, host: fullHost) == .zero)

  let withoutGroup = policy(cr4Allowed: controlBits, features: X64GuestFeatures(rawValue: X64GuestFeatures.avx.rawValue | X64GuestFeatures.avx2.rawValue))
  #expect(
    withoutGroup.answer(leaf: 0x24, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost) == .zero)

  let incoherent: (UInt32, UInt32) -> X64CpuidResult = { leaf, subleaf in
    syntheticHost(leaf: leaf, subleaf: subleaf, avx10Version: 0)
  }
  #expect(p.answer(leaf: 0x24, subleaf: 0, cr4: 0, xcr0: 1, host: incoherent) == .zero)
}

@Test func extendedLeavesAndRangeRulesAreExact() {
  let p = policy(cr4Allowed: controlBits)
  #expect(
    p.answer(leaf: 0x8000_0000, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost).eax
      == 0x8000_0008)
  let leaf1 = p.answer(leaf: 0x8000_0001, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
  #expect(leaf1.eax == 0)
  #expect(leaf1.ebx == 0)
  #expect(leaf1.ecx == (1 | 1 << 5 | 1 << 8))
  #expect(leaf1.edx == (1 << 11 | 1 << 20 | 1 << 26 | 1 << 27 | 1 << 29))
  let noRdtscp = policy(cr4Allowed: controlBits, rdtscp: false).answer(
    leaf: 0x8000_0001, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
  #expect(noRdtscp.edx & (1 << 27) == 0)
  #expect(
    p.answer(leaf: 0x8000_0007, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
      == result(0, 0, 0, 1 << 8))
  #expect(
    p.answer(leaf: 0x8000_0008, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost)
      == result((48 << 8) | 39, 0, 0, 0))
  #expect(p.answer(leaf: 0x25, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost) == .zero)
  #expect(p.answer(leaf: 0x8000_0009, subleaf: 0, cr4: 0, xcr0: 1, host: fullHost) == .zero)
}


@Test func x64GuestProcessorEvidenceComposesOnlyTheClosedIntersection() {
  #expect(X64GuestProcessorFeatureEvidence(word: X64GuestFeatures.all.rawValue) != nil)
  #expect(X64GuestProcessorFeatureEvidence(word: 1 << 62) == nil)
  #expect(X64GuestProcessorFeatureEvidence(word: X64GuestFeatures.avx2.rawValue) == nil)
  let empty: [X64GuestProcessorFeatureEvidence] = []
  empty.withUnsafeBufferPointer { buffer in
    #expect(X64GuestFeatures.composeMachineWide(processors: buffer) == nil)
  }
  let withoutAVX512 = X64GuestFeatures.all.rawValue & ~X64GuestFeatures.avx512.rawValue
  guard let first = X64GuestProcessorFeatureEvidence(word: X64GuestFeatures.all.rawValue),
    let second = X64GuestProcessorFeatureEvidence(word: withoutAVX512)
  else {
    #expect(Bool(false))
    return
  }
  [first, second].withUnsafeBufferPointer { buffer in
    let machine = X64GuestFeatures.composeMachineWide(processors: buffer)
    #expect(machine?.rawValue == withoutAVX512)
    #expect(machine?.contains(.avx512) == false)
    #expect(machine?.contains(.avx2) == true)
  }
}

@Test func x64GuestFeatureProjectionBindsSystemStateCapabilitiesExactly() {
  let machineComponents: UInt64 = 0xe7
  let none = X64GuestFeatures(rawValue: 0)
  #expect(none.extendedStateComponents(offerable: machineComponents) == 3)

  let avx = X64GuestFeatures(rawValue: X64GuestFeatures.avx.rawValue)
  #expect(avx.extendedStateComponents(offerable: machineComponents) == 7)
  #expect(X64GuestFeatures.all.extendedStateComponents(offerable: machineComponents) == machineComponents)
  // Non-vector components outside the XSAVE offerable closure pass through
  // unchanged; the capabilities constructor below still validates the whole
  // resulting contract.
  #expect(X64GuestFeatures.all.extendedStateComponents(offerable: 0x1e7) == 0x1e7)
  // A dependent group constructed without its dependency is malformed and
  // never projects a partial XCR0 contract.
  #expect(X64GuestFeatures(rawValue: X64GuestFeatures.avx2.rawValue).extendedStateComponents(offerable: machineComponents) == nil)

  guard let capabilities = X64GuestFeatures.all.systemCapabilities(
    guestPhysicalBits: 44, cr4Allowed: controlBits,
    machineExtendedStateComponents: machineComponents, rdtscp: true)
  else {
    Issue.record("coherent x64 system capabilities refused")
    return
  }
  #expect(capabilities.guestPhysicalBits == 44)
  #expect(capabilities.cr4Allowed == controlBits)
  #expect(capabilities.extendedStateComponents == machineComponents)
  #expect(capabilities.rdtscp)

  guard let narrowed = avx.systemCapabilities(
    guestPhysicalBits: 44, cr4Allowed: controlBits,
    machineExtendedStateComponents: machineComponents, rdtscp: false)
  else {
    Issue.record("narrowed x64 system capabilities refused")
    return
  }
  #expect(narrowed.extendedStateComponents == 7)
  #expect(!narrowed.rdtscp)
  #expect(X64GuestFeatures.all.systemCapabilities(
    guestPhysicalBits: 44, cr4Allowed: 1 << 13,
    machineExtendedStateComponents: machineComponents, rdtscp: true) == nil)
}
