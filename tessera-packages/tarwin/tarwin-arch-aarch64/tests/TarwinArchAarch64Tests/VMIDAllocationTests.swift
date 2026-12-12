import TarwinArchAarch64
import Testing

private func vmidAllocator(_ bits: UInt8) -> ArmVMIDAllocator {
  guard let allocator = ArmVMIDAllocator(vmidBits: bits) else {
    preconditionFailure("test allocator shape must be valid")
  }
  return allocator
}

private func vmidMachine(vmid16: Bool = false) throws -> ArmProcessorSetFeatures {
  let fields = [
    (1, 16, 1), (1, 20, 1), (1, 8, 1), (1, 24, 1), (2, 4, 1), (2, 0, 1),
    (3, 16, 1), (3, 20, 2), (3, 28, 1), (3, 44, 1), (3, 52, 2), (4, 4, 1),
    (4, 20, 2), (4, 12, 1), (4, 16, 1), (4, 32, 1), (4, 36, 1), (6, 20, 1),
    (7, 8, 1), (7, 20, 2), (8, 32, 1),
  ]
  var words = [UInt64](repeating: 0, count: 17)
  words[0] = 8
  words[9] = 62_500_000
  if vmid16 { words[7] |= UInt64(2) << 4 }
  for (row, shift, value) in fields { words[row] |= UInt64(value) << shift }
  let cpu = try #require(words.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  var machine = ArmProcessorSetFeatures()
  machine.insert(cpu)
  return machine
}

private func retirementContext(vmid: UInt16) throws -> ArmGuestTranslationContext {
  let control = try #require(
    ArmStage2TranslationControl(
      inputAddressBits: 36, outputAddressBits: 40, vmidBits: 8,
      format: .bits48, hardwareAccessFlag: false, hardwareDirtyState: false,
      optionalFeatures: []))
  return try #require(
    ArmGuestTranslationContext(control: control, physicalRoot: 0x4000, vmid: vmid))
}

@Test func processorBitmapAdmitsOnlyTheDenseLogicalProcessorNamespace() {
  var bitmap = ArmProcessorBitmap()
  let valid = bitmap.insert(ArmLogicalProcessor.limit - 1)
    && !bitmap.insert(ArmLogicalProcessor.limit)
    && bitmap.contains(ArmLogicalProcessor.limit - 1)
    && !bitmap.contains(ArmLogicalProcessor.limit)
  #expect(valid)
}

@Test func processorBitmapCoversTheWholeLogicalProcessorCeiling() {
  let bitmap = ArmProcessorBitmap(contiguousProcessorCount: ArmLogicalProcessor.limit)
  #expect(
    bitmap?.count == Int(ArmLogicalProcessor.limit)
      && bitmap?.contains(ArmLogicalProcessor.limit - 1) == true)
  #expect(ArmProcessorBitmap(contiguousProcessorCount: ArmLogicalProcessor.limit + 1) == nil)
}

@Test func vmidAllocatorWidthAdmissionIsExact() {
  #expect(ArmVMIDAllocator(vmidBits: 0) == nil)
  #expect(ArmVMIDAllocator(vmidBits: 7) == nil)
  #expect(ArmVMIDAllocator(vmidBits: 8)?.capacity == 256)
  #expect(ArmVMIDAllocator(vmidBits: 9) == nil)
  #expect(ArmVMIDAllocator(vmidBits: 16)?.capacity == 65_536)
  #expect(ArmVMIDAllocator(vmidBits: 17) == nil)
}

@Test func vmidAllocatorDerivesWidthOnlyFromSupportedMachineEvidence() throws {
  let narrow = try vmidMachine()
  #expect(ArmVMIDAllocator(machine: narrow)?.vmidBits == 8)
  let wide = try vmidMachine(vmid16: true)
  #expect(ArmVMIDAllocator(machine: wide)?.vmidBits == 16)
  #expect(ArmVMIDAllocator(machine: ArmProcessorSetFeatures()) == nil)
}

@Test func vmidZeroIsAllocatableOnAArch64AndWidthEightExhaustsExactly() {
  var allocator = vmidAllocator(8)
  #expect(allocator.allocate() == 0)
  #expect(allocator.allocate() == 1)
  var count = 2
  while allocator.allocate() != nil { count += 1 }
  #expect(count == 256)
}

@Test func vmidAllocatorCoversTheWholeArchitecturalPopulationExactlyOnce() {
  var allocator = vmidAllocator(16)
  var seen = InlineArray<1024, UInt64>(repeating: 0)
  var count = 0
  var distinct = true
  while let vmid = allocator.allocate() {
    let word = Int(vmid) / 64
    let bit = UInt64(1) << UInt64(vmid & 63)
    if seen[word] & bit != 0 { distinct = false }
    seen[word] |= bit
    count += 1
  }
  #expect(count == 65_536 && distinct)
}

@Test func vmidOwnershipStatesDistinguishWidthZeroLiveAndRetiring() {
  var allocator = vmidAllocator(8)
  guard let vmid = allocator.allocate() else {
    Issue.record("vmid allocation refused")
    return
  }
  let before = allocator.state(of: vmid)
  _ = allocator.beginRetirement(of: vmid, cachedProcessors: ArmProcessorBitmap())
  #expect(
    before == .allocated
      && allocator.state(of: vmid) == .retiring
      && allocator.state(of: 255) == .free
      && allocator.state(of: 256) == .unavailable)
}

@Test func vmidRetirementDoesNotReleaseBeforeCompletion() {
  var allocator = vmidAllocator(8)
  let vmid = allocator.allocate()
  let retirement = vmid.flatMap {
    allocator.beginRetirement(of: $0, cachedProcessors: ArmProcessorBitmap())
  }
  #expect(retirement != nil && allocator.allocate() != vmid)
}

@Test func vmidCompletesExactlyOnceWhenNoProcessorCachedIt() {
  var allocator = vmidAllocator(8)
  guard let vmid = allocator.allocate(),
    let retirement = allocator.beginRetirement(of: vmid, cachedProcessors: ArmProcessorBitmap())
  else {
    Issue.record("vmid allocation or retirement refused")
    return
  }
  let completed = allocator.completeRetirement(retirement)
    && !allocator.completeRetirement(retirement)
    && allocator.allocate() == vmid
  #expect(completed)
}

@Test func vmidRetirementProducesOnlyTheMatchingWholeContextShootdown() throws {
  var allocator = vmidAllocator(8)
  let machine = try vmidMachine()
  guard let vmid = allocator.allocate(),
    let retirement = allocator.beginRetirement(of: vmid, cachedProcessors: ArmProcessorBitmap()),
    let context = try? retirementContext(vmid: vmid)
  else {
    Issue.record("vmid retirement setup refused")
    return
  }
  let shootdown = try #require(retirement.shootdown(context: context, machine: machine))
  #expect(shootdown.extent == .context && shootdown.context.vmid == vmid)

  let wrongVMID: UInt16 = vmid == 255 ? 254 : vmid + 1
  let wrongContext = try retirementContext(vmid: wrongVMID)
  #expect(retirement.shootdown(context: wrongContext, machine: machine) == nil)
}

@Test func vmidRetirementCannotCompleteWhileAProcessorInvalidationIsPending() throws {
  var allocator = vmidAllocator(8)
  var processors = ArmProcessorBitmap()
  _ = processors.insert(2)
  let machine = try vmidMachine()
  guard let vmid = allocator.allocate(),
    let retirement = allocator.beginRetirement(of: vmid, cachedProcessors: processors),
    let context = try? retirementContext(vmid: vmid),
    retirement.shootdown(context: context, machine: machine) != nil
  else {
    Issue.record("vmid retirement setup refused")
    return
  }
  #expect(!allocator.completeRetirement(retirement) && retirement.isPending(2))
}

@Test func vmidRetirementConsumesExactCompletionEvidenceOncePerProcessor() throws {
  var allocator = vmidAllocator(8)
  var processors = ArmProcessorBitmap()
  _ = processors.insert(2)
  let machine = try vmidMachine()
  guard let vmid = allocator.allocate(),
    var retirement = allocator.beginRetirement(of: vmid, cachedProcessors: processors),
    let context = try? retirementContext(vmid: vmid),
    let shootdown = retirement.shootdown(context: context, machine: machine)
  else {
    Issue.record("vmid retirement setup refused")
    return
  }
  let consumed = retirement.recordCompletion(
    on: 2, outcome: .completed, shootdown: shootdown)
    && !retirement.recordCompletion(on: 2, outcome: .completed, shootdown: shootdown)
    && retirement.invalidationComplete
    && allocator.completeRetirement(retirement)
  #expect(consumed)
}

@Test func vmidRetirementRejectsWrongOutcomeExtentVMIDAndProcessor() throws {
  var allocator = vmidAllocator(8)
  var processors = ArmProcessorBitmap()
  _ = processors.insert(1)
  let machine = try vmidMachine()
  guard let vmid = allocator.allocate(),
    var retirement = allocator.beginRetirement(of: vmid, cachedProcessors: processors),
    let context = try? retirementContext(vmid: vmid),
    let shootdown = retirement.shootdown(context: context, machine: machine),
    let page = ArmGuestShootdown(
      .pages(startIPA: 0x4000, endIPA: 0x8000, leafOnly: false),
      context: context, machine: machine)
  else {
    Issue.record("vmid evidence setup refused")
    return
  }
  let wrongVMID: UInt16 = vmid == 255 ? 254 : vmid + 1
  let wrongContext = try retirementContext(vmid: wrongVMID)
  let wrongShootdown = try #require(
    ArmGuestShootdown(.context, context: wrongContext, machine: machine))

  let valid = !retirement.recordCompletion(
    on: 1, outcome: .contextMismatch, shootdown: shootdown)
    && !retirement.recordCompletion(on: 1, outcome: .completed, shootdown: page)
    && !retirement.recordCompletion(on: 1, outcome: .completed, shootdown: wrongShootdown)
    && !retirement.recordCompletion(on: 2, outcome: .completed, shootdown: shootdown)
    && retirement.isPending(1)
    && !allocator.completeRetirement(retirement)
  #expect(valid)
}

@Test func vmidRetirementTracksEveryLogicalProcessorAtMachineScale() throws {
  var allocator = vmidAllocator(8)
  let machine = try vmidMachine()
  guard let processors = ArmProcessorBitmap(contiguousProcessorCount: ArmLogicalProcessor.limit),
    let vmid = allocator.allocate(),
    var retirement = allocator.beginRetirement(of: vmid, cachedProcessors: processors),
    let context = try? retirementContext(vmid: vmid),
    let shootdown = retirement.shootdown(context: context, machine: machine)
  else {
    Issue.record("machine-scale retirement setup refused")
    return
  }
  var consumed = 0
  for processor in 0..<ArmLogicalProcessor.limit {
    if retirement.recordCompletion(
      on: processor, outcome: .completed, shootdown: shootdown)
    {
      consumed += 1
    }
  }
  #expect(
    consumed == Int(ArmLogicalProcessor.limit)
      && retirement.invalidationComplete
      && allocator.completeRetirement(retirement))
}

@Test func vmidRetirementRejectsAPendingShootdownRecord() throws {
  var allocator = vmidAllocator(8)
  var processors = ArmProcessorBitmap()
  _ = processors.insert(2)
  let machine = try vmidMachine()
  guard let vmid = allocator.allocate(),
    var retirement = allocator.beginRetirement(of: vmid, cachedProcessors: processors),
    let context = try? retirementContext(vmid: vmid),
    let shootdown = retirement.shootdown(context: context, machine: machine)
  else {
    Issue.record("vmid record-retirement setup refused")
    return
  }
  let record = ArmGuestShootdownRecord(shootdown)
  let consumed = retirement.recordCompletion(on: 2, record: record)
  #expect(!consumed && retirement.isPending(2) && !allocator.completeRetirement(retirement))
}
