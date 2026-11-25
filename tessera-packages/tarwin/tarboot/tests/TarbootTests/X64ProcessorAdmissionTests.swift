import Tarboot
import Testing

private func admission(_ raw: [UInt64]) -> X64ProcessorAdmission? {
  raw.withUnsafeBufferPointer { admitX64ProcessorEvidence($0) }
}

private func capableX64(vmx: Bool = true) -> [UInt64] {
  var words = [UInt64](repeating: 0, count: 36)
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
    words[32] = 1 << (32 + 7)
    words[33] = (1 << (32 + 1)) | (1 << (32 + 7))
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

  #expect(admission(Array(words.prefix(35))) == nil)
  var nonzeroReserved = words
  nonzeroReserved[34] = 1
  #expect(admission(nonzeroReserved) == nil)
  #expect(admission(words + [0]) == nil)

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

@Test func x64BootAdmissionRequiresVMXControlsOrSVMNPTAndAVIC() {
  let words = capableX64()
  #expect(admission(words)?.virtualization == true)

  var noPostedInterrupts = words
  noPostedInterrupts[32] = 0
  #expect(admission(noPostedInterrupts)?.virtualization == false)
  #expect(admission(noPostedInterrupts)?.mandatory == false)

  var noEPT = words
  noEPT[33] &= ~(1 << (32 + 1))
  #expect(admission(noEPT)?.virtualization == false)

  var noUnrestrictedGuest = words
  noUnrestrictedGuest[33] &= ~(1 << (32 + 7))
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
