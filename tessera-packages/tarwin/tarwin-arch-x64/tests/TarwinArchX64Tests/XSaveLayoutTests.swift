import Testing
import TarwinArchX64

private func cpuidRow(
  _ component: UInt8, size: UInt32, offset: UInt32, flags: UInt32 = 2, edx: UInt32 = 0
) -> X64XSaveComponentCPUIDRow? {
  X64XSaveComponentCPUIDRow(component: component, eax: size, ebx: offset, ecx: flags, edx: edx)
}

private func avx512Rows(zmmOffset: UInt32 = 1152) -> X64AVX512ComponentCPUIDRows? {
  guard let opmask = cpuidRow(X64XSaveComponent.opmask, size: 64, offset: 1088),
    let zmm = cpuidRow(X64XSaveComponent.zmmHi256, size: 512, offset: zmmOffset),
    let hi16 = cpuidRow(X64XSaveComponent.hi16ZMM, size: 1024, offset: 1664)
  else { return nil }
  return X64AVX512ComponentCPUIDRows(opmask: opmask, zmmHi256: zmm, hi16ZMM: hi16)
}

private func optionalEvidence(avx512: Bool = false, apx: Bool = false)
  -> X64OptionalMachineFeatureEvidence
{
  X64OptionalMachineFeatureEvidence(
    cpuid7EBX: avx512 ? UInt64(1) << 16 : 0,
    cpuid7EDX: 0,
    cpuid7Subleaf1EAX: 0,
    cpuid7Subleaf1EDX: apx ? UInt64(1) << 21 : 0,
    xsaveSubleaf0EAX: x64XSaveOrdinaryComponentMask
      | (avx512 ? x64XSaveAVX512ComponentMask : 0)
      | (apx ? x64XSaveAPXComponentMask : 0),
    xsaveSubleaf1EAX: 0,
    avx10Subleaf0EBX: 0)
}

private func composedLayout(
  evidence: X64OptionalMachineFeatureEvidence,
  avx512Rows: X64AVX512ComponentCPUIDRows? = nil,
  apxRow: X64XSaveComponentCPUIDRow? = nil
) -> X64EagerExtendedStateLayout? {
  x64EagerExtendedStateLayout(
    evidence: evidence, avx512Rows: avx512Rows, apxRow: apxRow).layout
}

@Test func xsaveComponentRowsAcceptOnlyArchitecturalUserRows() {
  let first = cpuidRow(X64XSaveComponent.opmask, size: 64, offset: 1088)
  #expect(first != nil)
  #expect(first?.component == X64XSaveComponent.opmask)
  #expect(first?.size == 64)
  #expect(first?.offset == 1088)
  #expect(first?.compacted64ByteAligned == true)
  let unaligned = cpuidRow(X64XSaveComponent.opmask, size: 64, offset: 1088, flags: 0)
  #expect(unaligned?.compacted64ByteAligned == false)

  // Subleafs zero and one are not component rows, supervisor rows have no
  // valid user-standard EBX offset, and reserved evidence is malformed.
  #expect(cpuidRow(1, size: 64, offset: 1088) == nil)
  #expect(cpuidRow(X64XSaveComponent.opmask, size: 64, offset: 1088, flags: 1) == nil)
  #expect(cpuidRow(X64XSaveComponent.opmask, size: 64, offset: 1088, flags: 4) == nil)
  #expect(cpuidRow(X64XSaveComponent.opmask, size: 64, offset: 1088, edx: 1) == nil)
  #expect(cpuidRow(X64XSaveComponent.opmask, size: 0, offset: 1088) == nil)
  #expect(cpuidRow(X64XSaveComponent.opmask, size: 64, offset: 0) == nil)
}

@Test func avx512RowsMustNameTheirExactComponentsAndFormOneDisjointLayout() {
  let rows = avx512Rows()
  #expect(rows != nil)
  #expect(rows?.layout != nil)
  #expect(rows?.layout?.storageBytes == 2688)

  guard let opmask = cpuidRow(X64XSaveComponent.opmask, size: 64, offset: 1088),
    let wrong = cpuidRow(X64XSaveComponent.hi16ZMM, size: 512, offset: 1152),
    let hi16 = cpuidRow(X64XSaveComponent.hi16ZMM, size: 1024, offset: 1664)
  else {
    Issue.record("valid rows were rejected")
    return
  }
  #expect(X64AVX512ComponentCPUIDRows(opmask: opmask, zmmHi256: wrong, hi16ZMM: hi16) == nil)
  #expect(avx512Rows(zmmOffset: 1088)?.layout == nil)
}

@Test func eagerLayoutCompositionBindsMachineEvidenceToExactRows() throws {
  // No optional eager unit: the baseline machine context is used instead.
  #expect(x64EagerExtendedStateLayout(evidence: optionalEvidence()) == .ordinary)
  #expect(!x64EagerExtendedStateLayout(evidence: optionalEvidence()).isMalformedEvidence)

  let vectorOnly = try #require(composedLayout(
    evidence: optionalEvidence(avx512: true), avx512Rows: avx512Rows()))
  #expect(vectorOnly.mask == x64XSaveEagerAVX512Mask)
  #expect(vectorOnly.storageBytes == 2688)
  #expect(vectorOnly.apx == nil)
  #expect(vectorOnly.avx512 != nil)
  #expect(vectorOnly.validStorage(address: 0xffff_8800_0040_0000, count: 2688))
  #expect(!vectorOnly.validStorage(address: 0xffff_8800_0040_0000, count: 2687))

  guard let apxCPUID = cpuidRow(X64APXState.component, size: 128, offset: 960) else {
    Issue.record("valid APX row was rejected")
    return
  }
  let apxOnly = try #require(composedLayout(
    evidence: optionalEvidence(apx: true), apxRow: apxCPUID))
  #expect(apxOnly.mask == x64XSaveOrdinaryComponentMask | x64XSaveAPXComponentMask)
  #expect(apxOnly.storageBytes == 1088)
  #expect(apxOnly.apx != nil)
  #expect(apxOnly.avx512 == nil)

  let both = try #require(composedLayout(
    evidence: optionalEvidence(avx512: true, apx: true),
    avx512Rows: avx512Rows(), apxRow: apxCPUID))
  #expect(both.mask == x64XSaveEagerAVX512Mask | x64XSaveAPXComponentMask)
  #expect(both.storageBytes == 2688)
  #expect(both.apx?.avx512 != nil)
  #expect(both.avx512 != nil)
}

@Test func eagerLayoutCompositionRefusesMismatchedOrMalformedRows() {
  guard let apxCPUID = cpuidRow(X64APXState.component, size: 128, offset: 960),
    let wrongComponent = cpuidRow(X64UserProtectionKeys.xsaveComponent, size: 8, offset: 960)
  else {
    Issue.record("valid rows were rejected")
    return
  }

  // Rows and usable evidence must correspond exactly in both directions.
  #expect(x64EagerExtendedStateLayout(
    evidence: optionalEvidence(avx512: true)) == .malformedEvidence)
  #expect(x64EagerExtendedStateLayout(
    evidence: optionalEvidence(), avx512Rows: avx512Rows()) == .malformedEvidence)
  #expect(x64EagerExtendedStateLayout(
    evidence: optionalEvidence(apx: true)) == .malformedEvidence)
  #expect(x64EagerExtendedStateLayout(
    evidence: optionalEvidence(), apxRow: apxCPUID) == .malformedEvidence)

  // A row for another component cannot become the APX registers, and
  // malformed sizes or overlapping offsets are rejected by the exact layout
  // validators rather than normalized.
  #expect(x64EagerExtendedStateLayout(
    evidence: optionalEvidence(apx: true), apxRow: wrongComponent) == .malformedEvidence)
  guard let badAPXSize = cpuidRow(X64APXState.component, size: 64, offset: 960) else {
    Issue.record("row decoder rejected a nonzero size")
    return
  }
  #expect(x64EagerExtendedStateLayout(
    evidence: optionalEvidence(apx: true), apxRow: badAPXSize) == .malformedEvidence)
  #expect(x64EagerExtendedStateLayout(
    evidence: optionalEvidence(avx512: true, apx: true),
    avx512Rows: avx512Rows(zmmOffset: 1088), apxRow: apxCPUID) == .malformedEvidence)
}

/// Processor admission and thread-layout publication are bounded fixed-work
/// operations: a million compositions, far more decisions than any machine
/// makes when CPUs come online, stay flat.
@Test func eagerLayoutCompositionCostIsFlat() throws {
  guard let rows = avx512Rows(),
    let apxCPUID = cpuidRow(X64APXState.component, size: 128, offset: 960)
  else {
    Issue.record("valid rows were rejected")
    return
  }
  let evidence = optionalEvidence(avx512: true, apx: true)
  let clock = ContinuousClock()
  var composed = 0
  let elapsed = clock.measure {
    for _ in 0..<1_000_000 {
      if x64EagerExtendedStateLayout(
        evidence: evidence, avx512Rows: rows, apxRow: apxCPUID).layout != nil
      {
        composed += 1
      }
    }
  }
  #expect(composed == 1_000_000)
  print("x64 eager XSAVE layout: 1000000 compositions in \(elapsed)")
  #expect(elapsed < .seconds(20))
}
