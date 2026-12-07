import Tarboot
import Testing

private func admission(_ raw: [UInt64]) -> X64ProcessorAdmission? {
  raw.withUnsafeBufferPointer { admitX64ProcessorEvidence($0) }
}

private func x64ShortfallText(_ text: StaticString) -> String {
  String(
    decoding: UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount),
    as: UTF8.self)
}

private func capableX64(vmx: Bool = true) -> [UInt64] {
  var words = [UInt64](repeating: 0, count: 44)
  words[0] = 0xd
  words[4] = 0x8000_000a
  words[10] = 0x76d8_3203 | (1 << 21) | (1 << 24)
  words[11] = (1 << 4) | (1 << 5) | (1 << 9)
  words[13] = 0x0004_0328 | (1 << 7) | (1 << 20)
  words[14] = (1 << 2) | (1 << 7) | (1 << 9) | (1 << 10)
  words[15] = 1 << 20
  words[18] = 0x21
  words[23] = 1 << 8
  words[24] = 7
  if vmx {
    words[10] |= 1 << 5
    words[40] = 1 << (32 + 7)
    words[41] = (1 << (32 + 1)) | (1 << (32 + 7))
  } else {
    words[18] |= 1 << 2
    words[31] = (1 << 0) | (1 << 13)
  }
  return words
}

@Test func x64BootAdmissionRequiresEveryMandatoryFeature() {
  let words = capableX64()
  guard let decoded = admission(words) else {
    Issue.record("expected a decodable x64 snapshot")
    return
  }
  #expect(decoded.mandatory)
  #expect(decoded.optionalFeatures == 0)

  #expect(admission(Array(words.prefix(43))) == nil)
  var nonzeroReserved = words
  nonzeroReserved[42] = 1
  #expect(admission(nonzeroReserved) == nil)
  #expect(admission(words + [0]) == nil)

  // CPUID rows are zero-extended register captures. Upper bits are malformed
  // evidence even when they do not overlap a feature bit this decoder reads.
  for index in 0..<40 {
    var extendedCPUID = words
    extendedCPUID[index] |= UInt64(1) << 32
    #expect(admission(extendedCPUID) == nil)
  }
  // The VMX capability rows are genuine 64-bit MSRs and remain interpretable.
  #expect(admission(words)?.virtualization == true)

  var missingVAES = words
  missingVAES[14] &= ~(1 << 9)
  #expect(admission(missingVAES)?.mandatory == false)

  var missingCET = words
  missingCET[14] &= ~(1 << 7)
  #expect(admission(missingCET)?.mandatory == false)
  missingCET = words
  missingCET[15] &= ~(1 << 20)
  #expect(admission(missingCET)?.mandatory == false)

  var missingSupervisor = words
  missingSupervisor[13] &= ~(1 << 7)
  #expect(admission(missingSupervisor)?.mandatory == false)
  missingSupervisor = words
  missingSupervisor[13] &= ~(1 << 20)
  #expect(admission(missingSupervisor)?.mandatory == false)
  missingSupervisor = words
  missingSupervisor[14] &= ~(1 << 2)
  #expect(admission(missingSupervisor)?.mandatory == false)

  var missingTimer = words
  missingTimer[23] &= ~(1 << 8)
  #expect(admission(missingTimer)?.mandatory == false)
  missingTimer = words
  missingTimer[10] &= ~(1 << 24)
  #expect(admission(missingTimer)?.mandatory == false)

  var missingX2APIC = words
  missingX2APIC[10] &= ~(1 << 21)
  #expect(admission(missingX2APIC)?.mandatory == false)
  missingX2APIC = words
  missingX2APIC[11] &= ~(1 << 4)
  #expect(admission(missingX2APIC)?.mandatory == false)
}

@Test func x64ShortfallEvidenceSeparatesMissingMandatoryRows() {
  let words = capableX64()
  var damaged: [[UInt64]] = []
  func without(_ index: Int, _ bit: Int) {
    var lacking = words
    lacking[index] &= ~(UInt64(1) << bit)
    damaged.append(lacking)
  }
  without(14, 7)  // shadow stacks
  without(15, 20)  // indirect branch tracking
  without(14, 10)  // vector carryless multiply
  without(14, 9)  // VAES in the x64.v3 closure
  without(13, 7)  // SMEP
  without(11, 9)  // local APIC
  without(11, 4)  // timestamp counter
  without(11, 5)  // model-specific registers
  without(10, 21)  // x2APIC
  without(23, 8)  // invariant TSC
  without(10, 24)  // TSC-deadline timer
  var noVirtualizationControls = words
  noVirtualizationControls[40] = 0
  damaged.append(noVirtualizationControls)

  let diagnostics = damaged.map { snapshot -> String in
    guard let admitted = admission(snapshot) else {
      Issue.record("damaged feature evidence must remain decodable")
      return ""
    }
    #expect(!admitted.mandatory)
    return x64ShortfallText(x64ProcessorShortfall(admitted))
  }
  #expect(Set(diagnostics).count == diagnostics.count)
}

@Test func x64BootAdmissionRequiresVMXControlsOrSVMNPTAndAVIC() {
  let words = capableX64()
  #expect(admission(words)?.virtualization == true)

  var noPostedInterrupts = words
  noPostedInterrupts[40] = 0
  #expect(admission(noPostedInterrupts)?.virtualization == false)
  #expect(admission(noPostedInterrupts)?.mandatory == false)

  var noEPT = words
  noEPT[41] &= ~(1 << (32 + 1))
  #expect(admission(noEPT)?.virtualization == false)

  var noUnrestrictedGuest = words
  noUnrestrictedGuest[41] &= ~(1 << (32 + 7))
  #expect(admission(noUnrestrictedGuest)?.virtualization == false)

  let svm = capableX64(vmx: false)
  #expect(admission(svm)?.virtualization == true)
  #expect(admission(svm)?.mandatory == true)

  var noNPT = svm
  noNPT[31] &= ~(1 << 0)
  #expect(admission(noNPT)?.virtualization == false)

  var noAVIC = svm
  noAVIC[31] &= ~(1 << 13)
  #expect(admission(noAVIC)?.virtualization == false)

  var beyondMaximum = svm
  beyondMaximum[4] = 0x8000_0007
  #expect(admission(beyondMaximum)?.virtualization == false)
}

@Test func x64BootAdmissionNeverInterpretsUnsupportedCPUIDRows() {
  var words = capableX64()
  words[0] = 1
  #expect(admission(words)?.namedBaseline == false)
  #expect(admission(words)?.mandatory == false)

  words = capableX64()
  words[4] = 0x8000_0001
  #expect(admission(words)?.invariantCounter == false)
  #expect(admission(words)?.mandatory == false)

  words = capableX64()
  words[0] = 7
  #expect(admission(words)?.namedBaseline == false)
  #expect(admission(words)?.mandatory == false)
}

@Test func x64BootAdmissionDecodesTheV4ClosureOnlyComplete() {
  var words = capableX64()
  #expect((admission(words)?.optionalFeatures ?? 0) & 1 == 0)

  words[13] |= (1 << 16) | (1 << 17) | (1 << 28) | (1 << 30) | (1 << 31)
  words[24] |= 7 << 5
  #expect((admission(words)?.optionalFeatures ?? 0) & 1 == 1)

  // Every instruction subset and every wide-vector state component is
  // needed: the closure is complete or absent.
  for bit in [16, 17, 28, 30, 31] {
    var missing = words
    missing[13] &= ~(1 << UInt64(bit))
    #expect((admission(missing)?.optionalFeatures ?? 0) & 1 == 0)
  }
  for bit in [5, 6, 7] {
    var missing = words
    missing[24] &= ~(1 << UInt64(bit))
    #expect((admission(missing)?.optionalFeatures ?? 0) & 1 == 0)
  }

  // Rows past the CPU-reported leaf maximum are never evidence.
  var noLeaf7 = words
  noLeaf7[0] = 1
  #expect((admission(noLeaf7)?.optionalFeatures ?? 0) & 1 == 0)
  var noLeafD = words
  noLeafD[0] = 7
  #expect((admission(noLeafD)?.optionalFeatures ?? 0) & 1 == 0)
}

@Test func x64BootAdmissionDecodesTheAMXClosureOnlyComplete() {
  var words = capableX64()
  #expect((admission(words)?.optionalFeatures ?? 0) & 2 == 0)

  words[15] |= (1 << 22) | (1 << 24) | (1 << 25)
  words[24] |= (1 << 17) | (1 << 18)
  #expect((admission(words)?.optionalFeatures ?? 0) & 2 == 2)

  // Every tile instruction subset and both tile XSAVE state components are
  // needed: the closure is complete or absent.
  for bit in [22, 24, 25] {
    var missing = words
    missing[15] &= ~(1 << UInt64(bit))
    #expect((admission(missing)?.optionalFeatures ?? 0) & 2 == 0)
  }
  for bit in [17, 18] {
    var missing = words
    missing[24] &= ~(1 << UInt64(bit))
    #expect((admission(missing)?.optionalFeatures ?? 0) & 2 == 0)
  }

  // Rows past the CPU-reported leaf maximum are never evidence.
  var noLeaf7 = words
  noLeaf7[0] = 1
  #expect((admission(noLeaf7)?.optionalFeatures ?? 0) & 2 == 0)
  var noLeafD = words
  noLeafD[0] = 7
  #expect((admission(noLeafD)?.optionalFeatures ?? 0) & 2 == 0)
}

@Test func x64BootAdmissionDecodesTheAVX10ClosureOnlyComplete() {
  var words = capableX64()
  #expect((admission(words)?.optionalFeatures ?? 0) & 4 == 0)

  words[0] = 0x24
  words[12] = 1  // leaf 7 subleaf 1 exists
  words[13] |= (1 << 16) | (1 << 17) | (1 << 21) | (1 << 28) | (1 << 30) | (1 << 31)
  words[14] |= (1 << 1) | (1 << 6) | (1 << 11) | (1 << 12) | (1 << 14)
  words[15] |= 1 << 23
  words[24] |= 7 << 5
  words[32] |= 1 << 5
  words[35] |= 1 << 19
  words[37] = 2 | (1 << 16) | (1 << 17) | (1 << 18)
  let admitted = admission(words)?.optionalFeatures ?? 0
  #expect(admitted & 4 == 4)
  #expect(admitted & (1 << 4) != 0)
  #expect(admitted & (1 << 5) != 0)
  #expect(admitted & (1 << 6) != 0)

  // Every publication-closure instruction subset, the AVX10 architecture
  // bit, version 2 and the wide-vector XSAVE state are needed.
  for (index, bit) in [(13, 21), (14, 1), (14, 6), (14, 11), (14, 12), (14, 14), (15, 23), (32, 5)] {
    var missing = words
    missing[index] &= ~(1 << UInt64(bit))
    #expect((admission(missing)?.optionalFeatures ?? 0) & 4 == 0)
  }
  var missing = words
  missing[24] &= ~(7 << 5)
  #expect((admission(missing)?.optionalFeatures ?? 0) & 4 == 0)
  missing = words
  missing[35] &= ~(1 << 19)
  #expect((admission(missing)?.optionalFeatures ?? 0) & 4 == 0)
  missing = words
  missing[37] = 1 | (1 << 16) | (1 << 17) | (1 << 18)
  #expect((admission(missing)?.optionalFeatures ?? 0) & 4 == 0)
  // A version without any implemented vector length, vector lengths without
  // the architectural version, and leaf-0x24 facts without the leaf-7
  // foundation bit are contradictory evidence. The CPU is refused rather
  // than receiving a narrower publication closure.
  missing = words
  missing[37] = 2
  #expect(admission(missing) == nil)
  missing = words
  missing[37] = 1 << 16
  #expect(admission(missing) == nil)
  missing = words
  missing[37] = 0
  #expect(admission(missing) == nil)
  missing = words
  missing[35] &= ~(1 << 19)
  #expect(admission(missing) == nil)

  // AVX10 version 1 is coherent evidence even though it is not enough for
  // the AVX10.2 publication closure.
  missing = words
  missing[37] = 1 | (1 << 16)
  #expect((admission(missing)?.optionalFeatures ?? 0) & 4 == 0)
  #expect((admission(missing)?.optionalFeatures ?? 0) & (1 << 4) != 0)

  // Rows outside the CPU-reported maximum leaf or subleaf are not evidence.
  missing = words
  missing[12] = 0
  #expect((admission(missing)?.optionalFeatures ?? 0) & 4 == 0)
  missing = words
  missing[0] = 0xd
  #expect((admission(missing)?.optionalFeatures ?? 0) & 4 == 0)
}

@Test func x64BootAdmissionDecodesAPXOnlyWithItsXSAVEState() {
  var words = capableX64()
  #expect((admission(words)?.optionalFeatures ?? 0) & 8 == 0)

  words[12] = 1
  words[35] |= 1 << 21
  words[24] |= 1 << 19
  #expect((admission(words)?.optionalFeatures ?? 0) & 8 == 8)

  var missing = words
  missing[35] &= ~(1 << 21)
  #expect((admission(missing)?.optionalFeatures ?? 0) & 8 == 0)
  missing = words
  missing[24] &= ~(1 << 19)
  #expect((admission(missing)?.optionalFeatures ?? 0) & 8 == 0)
  missing = words
  missing[12] = 0
  #expect((admission(missing)?.optionalFeatures ?? 0) & 8 == 0)
}


@Test func x64AVX10PublicationSurvivesOnlyACommonVectorLength() {
  let closure = X64BootOptionalFeatureBit.avx10Closure
  let first = closure | X64BootOptionalFeatureBit.avx10Vector128
    | X64BootOptionalFeatureBit.avx10Vector256
  let second = closure | X64BootOptionalFeatureBit.avx10Vector256
    | X64BootOptionalFeatureBit.avx10Vector512
  #expect(x64CanonicalCommonOptionalFeatures(first & second) & closure == closure)

  // Each CPU can publish AVX10.2 for itself, but one has only 128-bit
  // vectors and the other only 512-bit vectors. Their pairwise bit
  // intersection still contains the closure bit, so canonical machine-wide
  // evidence must remove it when no vector length is common.
  let disjointFirst = closure | X64BootOptionalFeatureBit.avx10Vector128
  let disjointSecond = closure | X64BootOptionalFeatureBit.avx10Vector512
  let disjoint = x64CanonicalCommonOptionalFeatures(disjointFirst & disjointSecond)
  #expect(disjoint & closure == 0)

  // The closure bit without vector rows is malformed evidence even before
  // any target encoding is asked to trust it.
  #expect(x64CanonicalCommonOptionalFeatures(closure) & closure == 0)
}
