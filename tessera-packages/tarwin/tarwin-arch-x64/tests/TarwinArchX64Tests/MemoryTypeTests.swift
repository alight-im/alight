import KCore
import TarwinArchX64
import Testing

/// The architectural reset PAT image. Its entry 6 is UC-, which is why the
/// kernel cannot use that index for write-combining memory before publication.
private let x64ResetPAT: UInt64 = 0x0007_0406_0007_0406

private struct PageAttributeRecordingMachine: X64PageAttributeRegisters {
  enum Event: Equatable {
    case read(UInt32)
    case write(UInt32, UInt64)
  }

  var value: UInt64
  var writeSticks = true
  private(set) var events: [Event] = []

  mutating func readMSR(_ number: UInt32) -> UInt64 {
    events.append(.read(number))
    return value
  }

  mutating func writeMSR(_ number: UInt32, _ newValue: UInt64) {
    events.append(.write(number, newValue))
    if writeSticks { value = newValue }
  }
}

private struct PageAttributeCountingMachine: X64PageAttributeRegisters {
  var value: UInt64
  private(set) var reads = 0
  private(set) var writes = 0

  mutating func readMSR(_ number: UInt32) -> UInt64 {
    reads += 1
    return value
  }

  mutating func writeMSR(_ number: UInt32, _ newValue: UInt64) {
    writes += 1
    value = newValue
  }
}

private struct MTRRRecordingMachine: X64MTRRRegisters {
  var values: [UInt32: UInt64]
  var reads: [UInt32] = []

  mutating func readMSR(_ number: UInt32) -> UInt64 {
    reads.append(number)
    return values[number] ?? 0
  }
}

@Test func tarwinPATSuppliesEveryCachePolicyWhileTheResetImageCannotSupplyWriteCombining() {
  let policies: [MemoryCachePolicy] = [.writeBack, .writeCombining, .uncached, .device]
  #expect(policies.allSatisfy { x64PageAttributeImage(x64CachePat, supplies: $0) })

  // The architectural reset table is correct for ordinary WB/UC memory, but
  // entry 6 is UC-. A write-combining leaf encoded through that index would
  // silently produce the wrong memory type, which is the gap publication closes.
  #expect(x64PageAttributeImage(x64ResetPAT, supplies: .writeBack))
  #expect(x64PageAttributeImage(x64ResetPAT, supplies: .uncached))
  #expect(!x64PageAttributeImage(x64ResetPAT, supplies: .writeCombining))

  // Publication is a minimal architectural correction: every reset entry is
  // preserved except entry 6, where UC- becomes WC. Entry 5 in particular
  // remains WT; Tarwin does not appropriate an unrelated firmware-visible
  // index merely because its own leaf encoders do not use it.
  for rawIndex in 0..<8 {
    let index = UInt8(rawIndex)
    let resetEntry = x64PageAttributeEntry(x64ResetPAT, index: index)
    let publishedEntry = x64PageAttributeEntry(x64CachePat, index: index)
    if index == 6 {
      #expect(resetEntry == .uncacheableMinus)
      #expect(publishedEntry == .writeCombining)
    } else {
      #expect(publishedEntry == resetEntry)
    }
  }
}

@Test func pageAttributeDecodingRejectsReservedEntriesAndIndexes() {
  #expect(x64PageAttributeEntry(x64CachePat, index: 8) == nil)

  // Memory-type encoding 2 is reserved even when placed in the write-back
  // entry's slot; it must not be interpreted as a cache-policy answer.
  let reserved = (x64CachePat & ~UInt64(0xff)) | 2
  #expect(x64PageAttributeEntry(reserved, index: 0) == nil)
  #expect(!x64PageAttributeImage(reserved, supplies: .writeBack))

  // Changing entry 6 back to UC- removes the write-combining result without
  // disturbing the independent write-back and uncacheable entries.
  let withoutWC = (x64CachePat & ~(UInt64(0xff) << 48)) | (UInt64(7) << 48)
  #expect(!x64PageAttributeImage(withoutWC, supplies: .writeCombining))
  #expect(x64PageAttributeImage(withoutWC, supplies: .writeBack))
  #expect(x64PageAttributeImage(withoutWC, supplies: .device))
}

@Test func pageAttributePublicationWritesTheWholeImageOnceAndProvesItByReadback() {
  var machine = PageAttributeRecordingMachine(value: x64ResetPAT)
  let outcome = x64PublishPageAttributeTable(
    evidence: X64PageAttributeEvidence(cpuid1EDX: UInt64(1) << 16),
    registers: &machine)

  #expect(outcome == .installed)
  #expect(machine.events == [
    .read(X64PageAttributeMSR.pat),
    .write(X64PageAttributeMSR.pat, x64CachePat),
    .read(X64PageAttributeMSR.pat),
  ])
  #expect(x64PageAttributeImage(machine.value, supplies: .writeCombining))
}

@Test func exactPageAttributePublicationIsIdempotentAndDoesNotRewriteTheMSR() {
  var machine = PageAttributeRecordingMachine(value: x64CachePat)
  let outcome = x64PublishPageAttributeTable(
    evidence: X64PageAttributeEvidence(cpuid1EDX: UInt64(1) << 16),
    registers: &machine)

  #expect(outcome == .alreadyExact)
  #expect(outcome.exact)
  #expect(machine.events == [.read(X64PageAttributeMSR.pat)])
}

@Test func pageAttributePublicationRefusesMissingEvidenceBeforeTouchingTheMachine() {
  var machine = PageAttributeRecordingMachine(value: x64ResetPAT)
  let outcome = x64PublishPageAttributeTable(
    evidence: X64PageAttributeEvidence(cpuid1EDX: 0),
    registers: &machine)

  #expect(outcome == .missingEvidence)
  #expect(!outcome.exact)
  #expect(machine.events.isEmpty)
  #expect(machine.value == x64ResetPAT)
}

@Test func pageAttributeReadbackMismatchIsFailureEvidenceRatherThanInstallation() {
  var machine = PageAttributeRecordingMachine(value: x64ResetPAT, writeSticks: false)
  let outcome = x64PublishPageAttributeTable(
    evidence: X64PageAttributeEvidence(cpuid1EDX: UInt64(1) << 16),
    registers: &machine)

  guard case .readbackMismatch(let observed) = outcome else {
    Issue.record("PAT publication did not report its readback mismatch")
    return
  }
  #expect(observed == x64ResetPAT)
  #expect(!outcome.exact)
  #expect(machine.events == [
    .read(X64PageAttributeMSR.pat),
    .write(X64PageAttributeMSR.pat, x64CachePat),
    .read(X64PageAttributeMSR.pat),
  ])
}

@Test func pageAttributePublicationRunsAtScale() {
  let evidence = X64PageAttributeEvidence(cpuid1EDX: UInt64(1) << 16)
  var machine = PageAttributeCountingMachine(value: x64ResetPAT)
  var installed = 0
  let clock = ContinuousClock()
  let elapsed = clock.measure {
    for _ in 0..<100_000 {
      machine.value = x64ResetPAT
      if x64PublishPageAttributeTable(evidence: evidence, registers: &machine) == .installed {
        installed += 1
      }
    }
  }
  #expect(installed == 100_000)
  #expect(machine.writes == 100_000)
  print("x64 PAT publication: 100000 exact installations in \(elapsed)")
}

private func fixedImages() -> InlineArray<11, UInt64> {
  InlineArray<11, UInt64>(repeating: 0)
}

private func defaultMTRRType(_ type: X64MemoryType = .writeBack) -> X64MTRRDefaultType {
  X64MTRRDefaultType(rawValue: UInt64(type.rawValue) | (1 << 10) | (1 << 11))!
}

private func mtrrCapabilities(vcnt: UInt8 = 1, fixed: Bool = true) -> X64MTRRCapabilities {
  X64MTRRCapabilities(rawValue: UInt64(vcnt) | (fixed ? 1 << 8 : 0) | (1 << 10))!
}

private func memoryType(
  _ physical: UInt64,
  _ capabilities: X64MTRRCapabilities,
  _ defaultType: X64MTRRDefaultType,
  _ fixed: X64MTRRFixedRanges?,
  _ variable: [X64MTRRVariableRange]
) -> X64MTRRMemoryTypeResult {
  variable.withUnsafeBufferPointer { ranges in
    x64MTRRMemoryType(
      at: physical, capabilities: capabilities, defaultType: defaultType,
      fixedRanges: fixed, variableRanges: ranges, physicalBits: 48)
  }
}

@Test func fixedMTRRImagesUseTheirArchitecturalByteOrder() {
  var images = fixedImages()
  // FIX64K byte zero controls 0x00000-0x0ffff and byte seven controls
  // 0x70000-0x7ffff. Put distinct legal types at both ends.
  images[0] = 0x0600_0000_0000_0001
  guard let fixed = X64MTRRFixedRanges(images: images) else {
    Issue.record("legal fixed MTRR bytes were rejected")
    return
  }
  #expect(fixed.type(at: 0) == .writeCombining)
  #expect(fixed.type(at: 0xffff) == .writeCombining)
  #expect(fixed.type(at: 0x10000) == .uncacheable)
  #expect(fixed.type(at: 0x70000) == .writeBack)
  #expect(fixed.type(at: 0x100000) == nil)
}

@Test func fixedRangesWinOverVariableRangesOnlyInsideTheFirstMegabyte() {
  var images = fixedImages()
  images[0] = UInt64(X64MemoryType.writeCombining.rawValue) << 56
  let fixed = X64MTRRFixedRanges(images: images)!
  let variable = X64MTRRVariableRange(
    baseAddress: 0, size: 0x200000, type: .uncacheable, physicalBits: 48)!
  let capabilities = mtrrCapabilities()
  #expect(memoryType(0x70000, capabilities, defaultMTRRType(), fixed, [variable])
    == .memoryType(.writeCombining))
  #expect(memoryType(0x100000, capabilities, defaultMTRRType(), fixed, [variable])
    == .memoryType(.uncacheable))
}

@Test func mtrrDisabledForcesUCAndFixedDisableFallsThroughToVariableRanges() {
  var disabled = defaultMTRRType()
  disabled = X64MTRRDefaultType(rawValue: disabled.rawValue & ~(UInt64(1) << 11))!
  let capabilities = mtrrCapabilities()
  #expect(memoryType(0, mtrrCapabilities(vcnt: 0), disabled, nil, [])
    == .memoryType(.uncacheable))

  var images = fixedImages()
  images[0] = UInt64(X64MemoryType.writeCombining.rawValue)
  let fixed = X64MTRRFixedRanges(images: images)!
  let noFixedEnable = X64MTRRDefaultType(
    rawValue: UInt64(X64MemoryType.writeBack.rawValue) | (1 << 11))!
  let variable = X64MTRRVariableRange(
    baseAddress: 0, size: 0x1000, type: .writeThrough, physicalBits: 48)!
  #expect(memoryType(0, capabilities, noFixedEnable, fixed, [variable])
    == .memoryType(.writeThrough))
}

@Test func variableMTRROverlapsFollowOnlyTheArchitecturallyDefinedPrecedence() {
  let capabilities = mtrrCapabilities(vcnt: 2)
  let outer = X64MTRRVariableRange(
    baseAddress: 0x200000, size: 0x200000, type: .writeBack, physicalBits: 48)!
  let uc = X64MTRRVariableRange(
    baseAddress: 0x200000, size: 0x100000, type: .uncacheable, physicalBits: 48)!
  let wt = X64MTRRVariableRange(
    baseAddress: 0x200000, size: 0x100000, type: .writeThrough, physicalBits: 48)!
  let wc = X64MTRRVariableRange(
    baseAddress: 0x200000, size: 0x100000, type: .writeCombining, physicalBits: 48)!

  // Identical overlaps are exact; UC dominates WB; WT dominates WB. WC+WB is
  // one of the combinations the architecture leaves undefined.
  #expect(memoryType(0x200000, capabilities, defaultMTRRType(), nil, [outer, outer])
    == .memoryType(.writeBack))
  #expect(memoryType(0x200000, capabilities, defaultMTRRType(), nil, [outer, uc])
    == .memoryType(.uncacheable))
  #expect(memoryType(0x200000, capabilities, defaultMTRRType(), nil, [outer, wt])
    == .memoryType(.writeThrough))
  #expect(memoryType(0x200000, capabilities, defaultMTRRType(), nil, [outer, wc])
    == .undefinedOverlap)
}

@Test func malformedMTRREvidenceIsRejectedRatherThanPartiallyScanned() {
  #expect(X64MTRRCapabilities(rawValue: 1 << 9) == nil)
  #expect(X64MTRRCapabilities(rawValue: 33) == nil)
  #expect(X64MTRRDefaultType(rawValue: 2 | (1 << 11)) == nil)
  #expect(X64MTRRDefaultType(rawValue: UInt64(1) << 12) == nil)

  var badFixed = fixedImages()
  badFixed[0] = 2
  #expect(X64MTRRFixedRanges(images: badFixed) == nil)
  #expect(X64MTRRVariableRange(base: 2, mask: 1 << 11, physicalBits: 48) == nil)
  #expect(X64MTRRVariableRange(base: 0, mask: (1 << 11) | 1, physicalBits: 48) == nil)

  // VCNT says two registers, but only one decoded pair is evidence. Scanning
  // that partial state would silently invent the missing firmware register.
  let range = X64MTRRVariableRange(
    baseAddress: 0, size: 4096, type: .writeBack, physicalBits: 48)!
  #expect(memoryType(0, mtrrCapabilities(vcnt: 2), defaultMTRRType(), nil, [range])
    == .malformed)

  // Enabled fixed-range machinery without fixed-register images cannot answer
  // inside its architectural domain. Above the first MiB the missing low-memory
  // images are irrelevant to the question and must not poison an exact variable
  // range answer.
  let highRange = X64MTRRVariableRange(
    baseAddress: 0x200000, size: 0x100000, type: .writeThrough, physicalBits: 48)!
  #expect(memoryType(0, mtrrCapabilities(), defaultMTRRType(), nil, [highRange])
    == .malformed)
  #expect(memoryType(0x200000, mtrrCapabilities(), defaultMTRRType(), nil, [highRange])
    == .memoryType(.writeThrough))
}

@Test func mtrrMachineReadsUseExactArchitecturalOrderAndValidateBeforePublication() {
  let range = X64MTRRVariableRange(
    baseAddress: 0x200000, size: 0x1000, type: .writeThrough, physicalBits: 48)!
  let sentinel = X64MTRRVariableRange(
    baseAddress: 0x400000, size: 0x1000, type: .writeBack, physicalBits: 48)!
  var values: [UInt32: UInt64] = [
    X64MTRRMSR.capabilities: 1 | (UInt64(1) << 8) | (UInt64(1) << 10),
    X64MTRRMSR.defaultType: 6 | (UInt64(1) << 10) | (UInt64(1) << 11),
    X64MTRRMSR.variableBase0: range.rawBase,
    X64MTRRMSR.variableMask(0)!: range.rawMask,
  ]
  for index in 0..<X64MTRRFixedRanges.registerCount {
    values[X64MTRRMSR.fixed(UInt8(index))!] = 0
  }
  var machine = MTRRRecordingMachine(values: values)

  guard let control = x64ReadMTRRControl(admitted: true, registers: &machine)
  else { Issue.record("strictly encoded MTRR control evidence was rejected"); return }
  #expect(control.capabilities.variableRangeCount == 1)
  #expect(machine.reads == [X64MTRRMSR.capabilities, X64MTRRMSR.defaultType])

  machine.reads.removeAll()
  #expect(x64ReadMTRRFixedRanges(
    capabilities: control.capabilities, registers: &machine) != nil)
  #expect(machine.reads == (0..<X64MTRRFixedRanges.registerCount).map {
    X64MTRRMSR.fixed(UInt8($0))!
  })

  machine.reads.removeAll()
  let output = UnsafeMutableBufferPointer<X64MTRRVariableRange>.allocate(capacity: 1)
  output.initialize(repeating: sentinel)
  defer {
    output.deinitialize()
    output.deallocate()
  }
  #expect(x64ReadMTRRVariableRanges(
    capabilities: control.capabilities,
    physicalBits: 48,
    output: output,
    registers: &machine))
  #expect(output[0] == range)
  #expect(machine.reads == [
    X64MTRRMSR.variableBase0,
    X64MTRRMSR.variableMask(0)!,
  ])

  machine.reads.removeAll()
  #expect(!x64ReadMTRRVariableRanges(
    capabilities: X64MTRRCapabilities(rawValue: 2)!,
    physicalBits: 48,
    output: output,
    registers: &machine))
  #expect(machine.reads.isEmpty)

  values[X64MTRRMSR.variableBase0] = 2
  output[0] = sentinel
  var malformed = MTRRRecordingMachine(values: values)
  #expect(!x64ReadMTRRVariableRanges(
    capabilities: control.capabilities,
    physicalBits: 48,
    output: output,
    registers: &malformed))
  #expect(output[0] == sentinel)

  machine.reads.removeAll()
  #expect(x64ReadMTRRControl(admitted: false, registers: &machine) == nil)
  #expect(machine.reads.isEmpty)
}

@Test func effectiveMemoryTypeCombinesPATAndMTRRUsingTheArchitecturalTable() {
  // Intel SDM table 14-7 is the architectural wire contract for Pentium III
  // and later memory-type composition. Exercise every representable MTRR row,
  // including write-protected memory whose row older editions left undefined.
  func row(
    _ mtrr: X64MemoryType, _ pat: X64MemoryType, _ effective: X64MemoryType?
  ) -> (mtrr: X64MemoryType, pat: X64MemoryType, effective: X64MemoryType?) {
    (mtrr, pat, effective)
  }
  let table = [
    row(.uncacheable, .uncacheable, .uncacheable),
    row(.uncacheable, .uncacheableMinus, .uncacheable),
    row(.uncacheable, .writeCombining, .writeCombining),
    row(.uncacheable, .writeThrough, .uncacheable),
    row(.uncacheable, .writeBack, .uncacheable),
    row(.uncacheable, .writeProtect, .uncacheable),

    row(.writeCombining, .uncacheable, .uncacheable),
    row(.writeCombining, .uncacheableMinus, .writeCombining),
    row(.writeCombining, .writeCombining, .writeCombining),
    row(.writeCombining, .writeThrough, .uncacheable),
    row(.writeCombining, .writeBack, .writeCombining),
    row(.writeCombining, .writeProtect, .uncacheable),

    row(.writeThrough, .uncacheable, .uncacheable),
    row(.writeThrough, .uncacheableMinus, .uncacheable),
    row(.writeThrough, .writeCombining, .writeCombining),
    row(.writeThrough, .writeThrough, .writeThrough),
    row(.writeThrough, .writeBack, .writeThrough),
    row(.writeThrough, .writeProtect, .writeProtect),

    row(.writeBack, .uncacheable, .uncacheable),
    row(.writeBack, .uncacheableMinus, .uncacheable),
    row(.writeBack, .writeCombining, .writeCombining),
    row(.writeBack, .writeThrough, .writeThrough),
    row(.writeBack, .writeBack, .writeBack),
    row(.writeBack, .writeProtect, .writeProtect),

    row(.writeProtect, .uncacheable, .uncacheable),
    row(.writeProtect, .uncacheableMinus, .writeCombining),
    row(.writeProtect, .writeCombining, .writeCombining),
    row(.writeProtect, .writeThrough, .writeThrough),
    row(.writeProtect, .writeBack, .writeProtect),
    row(.writeProtect, .writeProtect, .writeProtect),
  ]
  for entry in table {
    #expect(
      x64EffectiveMemoryType(mtrr: entry.mtrr, pat: entry.pat) == entry.effective,
      "MTRR \(entry.mtrr) with PAT \(entry.pat) did not compose architecturally")
  }

  // UC- is a PAT encoding, never a valid MTRR encoding. If it is nevertheless
  // presented as physical-range evidence the composition must fail closed.
  #expect(x64EffectiveMemoryType(mtrr: .uncacheableMinus, pat: .writeBack) == nil)
}

@Test func mtrrUniformityProvesLargePageGranulesAndRejectsMixedOrMalformedExtents() {
  let capabilities = mtrrCapabilities()
  let variable = X64MTRRVariableRange(
    baseAddress: 0x200000, size: 0x200000, type: .writeBack, physicalBits: 48)!
  var uniform: X64MemoryType?
  [variable].withUnsafeBufferPointer { ranges in
    uniform = x64MTRRUniformMemoryType(
      physical: 0x200000, size: 0x200000, capabilities: capabilities,
      defaultType: defaultMTRRType(), fixedRanges: nil, variableRanges: ranges,
      physicalBits: 48)
  }
  #expect(uniform == .writeBack)

  let splitWB = X64MTRRVariableRange(
    baseAddress: 0x200000, size: 0x100000, type: .writeBack, physicalBits: 48)!
  let splitUC = X64MTRRVariableRange(
    baseAddress: 0x300000, size: 0x100000, type: .uncacheable, physicalBits: 48)!
  var mixed: X64MemoryType?
  [splitWB, splitUC].withUnsafeBufferPointer { ranges in
    mixed = x64MTRRUniformMemoryType(
      physical: 0x200000, size: 0x200000, capabilities: mtrrCapabilities(vcnt: 2),
      defaultType: defaultMTRRType(), fixedRanges: nil, variableRanges: ranges,
      physicalBits: 48)
  }
  #expect(mixed == nil)

  [variable].withUnsafeBufferPointer { ranges in
    #expect(x64MTRRUniformMemoryType(
      physical: 0x200001, size: 4096, capabilities: capabilities,
      defaultType: defaultMTRRType(), fixedRanges: nil, variableRanges: ranges,
      physicalBits: 48) == nil)
  }
}

@Test func crossProcessorMTRRConsistencyComparesExactMachineImages() {
  let first = X64MTRRVariableRange(
    baseAddress: 0x200000, size: 0x100000, type: .writeBack, physicalBits: 48)!
  var secondRaw = first.rawBase
  secondRaw |= 1 << 8
  #expect(X64MTRRVariableRange(base: secondRaw, mask: first.rawMask, physicalBits: 48) == nil)

  [first].withUnsafeBufferPointer { a in
    [first].withUnsafeBufferPointer { b in
      #expect(x64MTRRMemoryMapsConsistent(
        capabilities: mtrrCapabilities(), firstDefaultType: defaultMTRRType(),
        secondDefaultType: defaultMTRRType(), firstFixedRanges: nil,
        secondFixedRanges: nil, firstVariableRanges: a, secondVariableRanges: b))
    }
  }

  let second = X64MTRRVariableRange(
    baseAddress: 0x200000, size: 0x200000, type: .writeBack, physicalBits: 48)!
  [first].withUnsafeBufferPointer { a in
    [second].withUnsafeBufferPointer { b in
      #expect(!x64MTRRMemoryMapsConsistent(
        capabilities: mtrrCapabilities(), firstDefaultType: defaultMTRRType(),
        secondDefaultType: defaultMTRRType(), firstFixedRanges: nil,
        secondFixedRanges: nil, firstVariableRanges: a, secondVariableRanges: b))
    }
  }
}

@Test func mtrrLookupCostDoesNotGrowWithAddressMagnitude() {
  let capabilities = mtrrCapabilities()
  let range = X64MTRRVariableRange(
    baseAddress: 0x100000000, size: 0x100000000, type: .writeBack, physicalBits: 48)!
  let elapsed = ContinuousClock().measure {
    [range].withUnsafeBufferPointer { ranges in
      for index in 0..<100_000 {
        let result = x64MTRRMemoryType(
          at: 0x100000000 + UInt64(index & 1023) * 4096,
          capabilities: capabilities, defaultType: defaultMTRRType(),
          fixedRanges: nil, variableRanges: ranges, physicalBits: 48)
        #expect(result == .memoryType(.writeBack))
      }
    }
  }
  print("x64 MTRR lookup: 100000 high-address resolutions in \(elapsed)")
}

@Test func mtrrRegisterReadPublishesOnlyTheImplementedPairCountAtScale() {
  let range = X64MTRRVariableRange(
    baseAddress: 0x200000, size: 0x1000, type: .writeBack, physicalBits: 48)!
  var values: [UInt32: UInt64] = [:]
  for index in 0..<32 {
    values[X64MTRRMSR.variableBase(UInt8(index))!] = range.rawBase
    values[X64MTRRMSR.variableMask(UInt8(index))!] = range.rawMask
  }
  var machine = MTRRRecordingMachine(values: values)
  let capabilities = X64MTRRCapabilities(rawValue: 32)!
  let output = UnsafeMutableBufferPointer<X64MTRRVariableRange>.allocate(capacity: 32)
  output.initialize(repeating: range)
  defer {
    output.deinitialize()
    output.deallocate()
  }

  let elapsed = ContinuousClock().measure {
    for _ in 0..<1000 {
      #expect(x64ReadMTRRVariableRanges(
        capabilities: capabilities,
        physicalBits: 48,
        output: output,
        registers: &machine))
    }
  }
  #expect(machine.reads.count == 1000 * 32 * 2)
  #expect(output[31] == range)
  print("x64 MTRR read: 1000 complete 32-pair publications in \(elapsed)")
}
