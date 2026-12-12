import Testing
import TarwinArchX64

@Test func avx10EvidenceRequiresCoherentVersionAndVectorLengthRows() {
  let edx = UInt64(1) << 19
  let widths = (UInt64(1) << 16) | (UInt64(1) << 17) | (UInt64(1) << 18)
  let complete = X64AVX10MachineEvidence(cpuid7Subleaf1EDX: edx, cpuid24Subleaf0EBX: widths | 2)
  #expect(complete.foundation)
  #expect(complete.version == 2)
  #expect(complete.vector128 && complete.vector256 && complete.vector512)
  #expect(complete.usableInstructions && complete.requiresEagerState)

  // A presence bit without a usable version/vector-length leaf is malformed
  // evidence and cannot expose instructions or require a wider context.
  #expect(!X64AVX10MachineEvidence(cpuid7Subleaf1EDX: edx, cpuid24Subleaf0EBX: widths).usableInstructions)
  #expect(!X64AVX10MachineEvidence(cpuid7Subleaf1EDX: edx, cpuid24Subleaf0EBX: 2).usableInstructions)

  // Leaf-24 bits without the architecture enumeration are unrelated data.
  let absent = X64AVX10MachineEvidence(cpuid7Subleaf1EDX: 0, cpuid24Subleaf0EBX: widths | 2)
  #expect(!absent.foundation && absent.version == 0 && !absent.vector512)
}

@Test func avx10AloneRequiresTheSharedZMMStateImage() {
  let xcr0 = x64XSaveEagerAVX512Mask
  let evidence = X64AVX512MachineEvidence(cpuid7EBX: 0, xcr0ValidLow32: xcr0, avx10Foundation: true)
  #expect(!evidence.foundation)
  #expect(evidence.requiresEagerState && evidence.usableEagerState)

  let enabled = x64XCR0AVX512MachineValue(current: x64XSaveOrdinaryComponentMask, evidence: evidence)
  #expect(enabled == x64XSaveEagerAVX512Mask)

  // If the CPU's XCR0-valid rows omit even one shared component, neither
  // AVX-512 nor AVX10 may be exposed on that evidence.
  let missingHi16 = X64AVX512MachineEvidence(
    cpuid7EBX: 0, xcr0ValidLow32: xcr0 & ~(UInt64(1) << 7), avx10Foundation: true)
  #expect(missingHi16.requiresEagerState && !missingHi16.usableEagerState)
  #expect(x64XCR0AVX512MachineValue(current: x64XSaveOrdinaryComponentMask, evidence: missingHi16) == nil)
}

@Test func optionalMachineEvidenceDecomposesEveryArchitecturalLeaf() {
  let avx10Row = UInt64(1) | (UInt64(1) << 18)
  let evidence = X64OptionalMachineFeatureEvidence(
    cpuid7EBX: UInt64(1) << 16,
    cpuid7EDX: (UInt64(1) << 22) | (UInt64(1) << 24) | (UInt64(1) << 25),
    cpuid7Subleaf1EAX: (UInt64(1) << 6) | (UInt64(1) << 17),
    cpuid7Subleaf1EDX: (UInt64(1) << 19) | (UInt64(1) << 21),
    xsaveSubleaf0EAX: x64XSaveEagerAVX512Mask | x64XSaveAMXComponentMask
      | x64XSaveAPXComponentMask,
    xsaveSubleaf1EAX: UInt64(1) << 4,
    avx10Subleaf0EBX: avx10Row)

  #expect(evidence.avx512.foundation && evidence.avx512.usableEagerState)
  #expect(evidence.avx10.version == 1 && evidence.avx10.vector512)
  #expect(evidence.requiresEagerZMMState && evidence.usableEagerZMMState)
  #expect(evidence.amx.usableLazyAMX && evidence.amx.bf16 && evidence.amx.int8)
  #expect(evidence.apx.usableEagerState)
  #expect(evidence.lass && evidence.fred)

  // Each independently controlled unit disappears with its own evidence
  // rather than being inferred from another optional unit.
  let plain = X64OptionalMachineFeatureEvidence(
    cpuid7EBX: 0, cpuid7EDX: 0, cpuid7Subleaf1EAX: 0, cpuid7Subleaf1EDX: 0,
    xsaveSubleaf0EAX: x64XSaveOrdinaryComponentMask, xsaveSubleaf1EAX: 0,
    avx10Subleaf0EBX: avx10Row)
  #expect(!plain.requiresEagerZMMState)
  #expect(!plain.amx.usableLazyAMX)
  #expect(!plain.apx.usableEagerState)
  #expect(!plain.lass && !plain.fred)
}

@Test func movdir64bEvidenceIsExactAndIntersectsMachineWide() {
  func evidence(_ ecx: UInt64) -> X64OptionalMachineFeatureEvidence {
    X64OptionalMachineFeatureEvidence(
      cpuid7EBX: 0, cpuid7EDX: 0, cpuid7Subleaf1EAX: 0, cpuid7Subleaf1EDX: 0,
      xsaveSubleaf0EAX: x64XSaveOrdinaryComponentMask, xsaveSubleaf1EAX: 0,
      avx10Subleaf0EBX: 0, cpuid7ECX: ecx)
  }

  let present = evidence(UInt64(1) << 28)
  let absent = evidence(0)
  #expect(present.movdir64b)
  #expect(!absent.movdir64b)
  #expect(present.intersected(with: present).movdir64b)
  #expect(!present.intersected(with: absent).movdir64b)

  var one = X64OptionalMachineFeatureSet()
  #expect(!one.movdir64bOnEveryCPU)
  one.insert(present)
  #expect(one.movdir64bOnEveryCPU)
  one.insert(absent)
  #expect(!one.movdir64bOnEveryCPU)
}

@Test func machineWideOptionalEvidenceIsTheExactIntersection() {
  func evidence(
    avx512F: Bool, amxTile: Bool, apx: Bool, lass: Bool, fred: Bool,
    version: UInt64, widths: UInt64
  ) -> X64OptionalMachineFeatureEvidence {
    X64OptionalMachineFeatureEvidence(
      cpuid7EBX: avx512F ? UInt64(1) << 16 : 0,
      cpuid7EDX: amxTile ? UInt64(1) << 24 : 0,
      cpuid7Subleaf1EAX: (lass ? UInt64(1) << 6 : 0) | (fred ? UInt64(1) << 17 : 0),
      cpuid7Subleaf1EDX: (apx ? UInt64(1) << 21 : 0) | UInt64(1) << 19,
      xsaveSubleaf0EAX: x64XSaveEagerAVX512Mask | x64XSaveAMXComponentMask
        | x64XSaveAPXComponentMask,
      xsaveSubleaf1EAX: UInt64(1) << 4,
      avx10Subleaf0EBX: version | widths)
  }

  let wide512 = (UInt64(1) << 17) | (UInt64(1) << 18)
  let wide256 = UInt64(1) << 17
  let first = evidence(
    avx512F: true, amxTile: true, apx: true, lass: true, fred: true,
    version: 2, widths: wide512)
  let second = evidence(
    avx512F: false, amxTile: true, apx: false, lass: true, fred: false,
    version: 1, widths: wide256)
  let common = first.intersected(with: second)

  #expect(!common.avx512.foundation)
  #expect(common.amx.usableLazyAMX)
  #expect(!common.apx.usableEagerState)
  #expect(common.lass && !common.fred)
  #expect(common.avx10.version == 1)
  #expect(common.avx10.vector256 && !common.avx10.vector512)
  #expect(common.avx10.usableInstructions && common.usableEagerZMMState)

  // A CPU with malformed AVX10 leaf-24 evidence removes the machine-wide
  // feature even when its presence bit is set.
  let malformed = X64OptionalMachineFeatureEvidence(
    cpuid7EBX: 0, cpuid7EDX: 0, cpuid7Subleaf1EAX: 0,
    cpuid7Subleaf1EDX: UInt64(1) << 19,
    xsaveSubleaf0EAX: x64XSaveEagerAVX512Mask, xsaveSubleaf1EAX: 0,
    avx10Subleaf0EBX: 0)
  #expect(!first.intersected(with: malformed).avx10.usableInstructions)
}

@Test func avx102PublicationClosureRequiresEverySubsetAndWideVectorState() {
  let v4EBX = (UInt64(1) << 16) | (UInt64(1) << 17) | (UInt64(1) << 28)
    | (UInt64(1) << 30) | (UInt64(1) << 31)
  let publicationEBX = v4EBX | (UInt64(1) << 21)
  let publicationECX = (UInt64(1) << 1) | (UInt64(1) << 6) | (UInt64(1) << 11)
    | (UInt64(1) << 12) | (UInt64(1) << 14)
  let widths = (UInt64(1) << 16) | (UInt64(1) << 17) | (UInt64(1) << 18)

  func evidence(
    ebx: UInt64 = publicationEBX,
    ecx: UInt64 = publicationECX,
    edx: UInt64 = UInt64(1) << 23,
    subleaf1EAX: UInt64 = UInt64(1) << 5,
    subleaf1EDX: UInt64 = UInt64(1) << 19,
    xsave: UInt64 = x64XSaveEagerAVX512Mask,
    version: UInt64 = 2,
    widthMask: UInt64 = widths
  ) -> X64OptionalMachineFeatureEvidence {
    X64OptionalMachineFeatureEvidence(
      cpuid7EBX: ebx,
      cpuid7EDX: edx,
      cpuid7Subleaf1EAX: subleaf1EAX,
      cpuid7Subleaf1EDX: subleaf1EDX,
      xsaveSubleaf0EAX: xsave,
      xsaveSubleaf1EAX: 0,
      avx10Subleaf0EBX: widthMask | version,
      cpuid7ECX: ecx)
  }

  let complete = evidence()
  #expect(complete.avx512.tesseraV4Instructions)
  #expect(complete.avx512.ifma && complete.avx512.vbmi && complete.avx512.vbmi2)
  #expect(complete.avx512.vnni && complete.avx512.bitalg && complete.avx512.vpopcntdq)
  #expect(complete.avx512.fp16 && complete.avx512.bf16)
  #expect(complete.avx512.tesseraV4PublicationClosure)
  #expect(complete.avx512.tesseraAVX512PublicationClosure)
  #expect(complete.tesseraAVX102PublicationClosure)

  // The v4 instruction bits without the corresponding switchable vector
  // state are hardware evidence, not a publication closure user code can run.
  let instructionsWithoutState = evidence(xsave: x64XSaveOrdinaryComponentMask)
  #expect(instructionsWithoutState.avx512.tesseraV4Instructions)
  #expect(!instructionsWithoutState.avx512.tesseraV4PublicationClosure)
  #expect(!instructionsWithoutState.tesseraAVX102PublicationClosure)

  // Every independently enumerated subset is part of the publication
  // contract: losing any one downgrades the evidence rather than widening a
  // partial CPU into x64.avx10_2.
  #expect(!evidence(ebx: publicationEBX & ~(UInt64(1) << 16)).tesseraAVX102PublicationClosure)
  #expect(!evidence(ebx: publicationEBX & ~(UInt64(1) << 21)).tesseraAVX102PublicationClosure)
  #expect(!evidence(ecx: publicationECX & ~(UInt64(1) << 1)).tesseraAVX102PublicationClosure)
  #expect(!evidence(ecx: publicationECX & ~(UInt64(1) << 6)).tesseraAVX102PublicationClosure)
  #expect(!evidence(ecx: publicationECX & ~(UInt64(1) << 11)).tesseraAVX102PublicationClosure)
  #expect(!evidence(ecx: publicationECX & ~(UInt64(1) << 12)).tesseraAVX102PublicationClosure)
  #expect(!evidence(ecx: publicationECX & ~(UInt64(1) << 14)).tesseraAVX102PublicationClosure)
  #expect(!evidence(edx: 0).tesseraAVX102PublicationClosure)
  #expect(!evidence(subleaf1EAX: 0).tesseraAVX102PublicationClosure)
  #expect(!evidence(xsave: x64XSaveEagerAVX512Mask & ~(UInt64(1) << 7)).tesseraAVX102PublicationClosure)

  // AVX10 version 2 is a versioned publication boundary: version 1 and a
  // leaf without the architecture bit are both incomplete evidence.
  #expect(!evidence(version: 1).tesseraAVX102PublicationClosure)
  #expect(!evidence(subleaf1EDX: 0).tesseraAVX102PublicationClosure)
  #expect(!evidence(widthMask: 0).tesseraAVX102PublicationClosure)
}

@Test func avx102PublicationClosureIntersectsMachineWideExactly() {
  let publicationEBX = (UInt64(1) << 16) | (UInt64(1) << 17) | (UInt64(1) << 21)
    | (UInt64(1) << 28) | (UInt64(1) << 30) | (UInt64(1) << 31)
  let publicationECX = (UInt64(1) << 1) | (UInt64(1) << 6) | (UInt64(1) << 11)
    | (UInt64(1) << 12) | (UInt64(1) << 14)
  let widths = (UInt64(1) << 16) | (UInt64(1) << 17) | (UInt64(1) << 18)
  func evidence(
    ebx: UInt64 = publicationEBX,
    ecx: UInt64 = publicationECX,
    edx: UInt64 = UInt64(1) << 23,
    subleaf1EAX: UInt64 = UInt64(1) << 5,
    xsave: UInt64 = x64XSaveEagerAVX512Mask,
    version: UInt64 = 3
  ) -> X64OptionalMachineFeatureEvidence {
    X64OptionalMachineFeatureEvidence(
      cpuid7EBX: ebx,
      cpuid7EDX: edx,
      cpuid7Subleaf1EAX: subleaf1EAX,
      cpuid7Subleaf1EDX: UInt64(1) << 19,
      xsaveSubleaf0EAX: xsave,
      xsaveSubleaf1EAX: 0,
      avx10Subleaf0EBX: widths | version,
      cpuid7ECX: ecx)
  }

  let complete = evidence()
  #expect(complete.intersected(with: evidence(version: 2)).tesseraAVX102PublicationClosure)
  #expect(
    !complete.intersected(
      with: evidence(ebx: publicationEBX & ~(UInt64(1) << 21))
    ).tesseraAVX102PublicationClosure)
  #expect(
    !complete.intersected(
      with: evidence(ecx: publicationECX & ~(UInt64(1) << 6))
    ).tesseraAVX102PublicationClosure)
  #expect(!complete.intersected(with: evidence(edx: 0)).tesseraAVX102PublicationClosure)
  #expect(
    !complete.intersected(with: evidence(subleaf1EAX: 0)).tesseraAVX102PublicationClosure)
  #expect(
    !complete.intersected(
      with: evidence(xsave: x64XSaveEagerAVX512Mask & ~(UInt64(1) << 6))
    ).tesseraAVX102PublicationClosure)
  #expect(!complete.intersected(with: evidence(version: 1)).tesseraAVX102PublicationClosure)
}

@Test func optionalMachineFeatureSetAdmitsOnlyEvidenceEveryCPUShares() {
  let v4EBX = (UInt64(1) << 16) | (UInt64(1) << 17) | (UInt64(1) << 28)
    | (UInt64(1) << 30) | (UInt64(1) << 31)
  let widths = (UInt64(1) << 16) | (UInt64(1) << 17) | (UInt64(1) << 18)
  let fullXSAVE = x64XSaveEagerAVX512Mask | x64XSaveAMXComponentMask
    | x64XSaveAPXComponentMask | X64UserProtectionKeys.xsaveComponentMask

  func evidence(
    ebx: UInt64 = v4EBX | (UInt64(1) << 21),
    ecx: UInt64 = (UInt64(1) << 1) | (UInt64(1) << 3) | (UInt64(1) << 6)
      | (UInt64(1) << 11) | (UInt64(1) << 12) | (UInt64(1) << 14),
    edx: UInt64 = (UInt64(1) << 22) | (UInt64(1) << 23) | (UInt64(1) << 24)
      | (UInt64(1) << 25),
    subleaf1EAX: UInt64 = (UInt64(1) << 5) | (UInt64(1) << 6) | (UInt64(1) << 17),
    subleaf1EDX: UInt64 = (UInt64(1) << 19) | (UInt64(1) << 21),
    xsave0: UInt64 = fullXSAVE,
    xsave1: UInt64 = UInt64(1) << 4,
    avx10: UInt64 = widths | 3
  ) -> X64OptionalMachineFeatureEvidence {
    X64OptionalMachineFeatureEvidence(
      cpuid7EBX: ebx,
      cpuid7EDX: edx,
      cpuid7Subleaf1EAX: subleaf1EAX,
      cpuid7Subleaf1EDX: subleaf1EDX,
      xsaveSubleaf0EAX: xsave0,
      xsaveSubleaf1EAX: xsave1,
      avx10Subleaf0EBX: avx10,
      cpuid7ECX: ecx)
  }

  let empty = X64OptionalMachineFeatureSet()
  #expect(empty.cpuCount == 0)
  #expect(empty.machineWideEvidence == nil)
  #expect(!empty.usableEagerZMMStateOnEveryCPU)
  #expect(!empty.tesseraV4PublicationClosureOnEveryCPU)
  #expect(!empty.tesseraAVX102PublicationClosureOnEveryCPU)
  #expect(!empty.usableLazyAMXOnEveryCPU)
  #expect(!empty.usableAPXEagerStateOnEveryCPU)
  #expect(!empty.lassOnEveryCPU)
  #expect(!empty.fredOnEveryCPU)
  #expect(!empty.userProtectionKeyStateOnEveryCPU)

  let complete = evidence()
  var one = X64OptionalMachineFeatureSet()
  one.insert(complete)
  #expect(one.cpuCount == 1)
  #expect(one.machineWideEvidence == complete)
  #expect(one.usableEagerZMMStateOnEveryCPU)
  #expect(one.tesseraV4PublicationClosureOnEveryCPU)
  #expect(one.tesseraAVX102PublicationClosureOnEveryCPU)
  #expect(one.usableLazyAMXOnEveryCPU)
  #expect(one.usableAPXEagerStateOnEveryCPU)
  #expect(one.lassOnEveryCPU)
  #expect(one.fredOnEveryCPU)
  #expect(one.userProtectionKeyStateOnEveryCPU)

  // Folding identical live evidence twice is exact machine-wide evidence;
  // folding a CPU missing independent controls removes only those controls.
  var twice = X64OptionalMachineFeatureSet()
  twice.insert(complete)
  twice.insert(complete)
  #expect(twice.cpuCount == 2)
  #expect(twice.machineWideEvidence == complete)

  let narrower = evidence(
    subleaf1EAX: (UInt64(1) << 5) | (UInt64(1) << 17),
    subleaf1EDX: UInt64(1) << 19,
    xsave0: fullXSAVE & ~x64XSaveAPXComponentMask,
    xsave1: 0,
    avx10: (UInt64(1) << 17) | 2)
  var heterogeneous = X64OptionalMachineFeatureSet()
  heterogeneous.insert(complete)
  heterogeneous.insert(narrower)
  guard let common = heterogeneous.machineWideEvidence else {
    Issue.record("machine-wide optional evidence missing")
    return
  }
  #expect(heterogeneous.cpuCount == 2)
  #expect(common.avx10.version == 2)
  #expect(common.avx10.vector256 && !common.avx10.vector512)
  #expect(common.tesseraAVX102PublicationClosure)
  #expect(!common.lass && common.fred)
  #expect(!common.apx.usableEagerState)
  #expect(!common.amx.usableLazyAMX)
  #expect(!heterogeneous.lassOnEveryCPU)
  #expect(heterogeneous.fredOnEveryCPU)
  #expect(!heterogeneous.usableAPXEagerStateOnEveryCPU)
  #expect(!heterogeneous.usableLazyAMXOnEveryCPU)

  // Insertion order cannot change intersection evidence.
  var reversed = X64OptionalMachineFeatureSet()
  reversed.insert(narrower)
  reversed.insert(complete)
  #expect(reversed.machineWideEvidence == common)
}
