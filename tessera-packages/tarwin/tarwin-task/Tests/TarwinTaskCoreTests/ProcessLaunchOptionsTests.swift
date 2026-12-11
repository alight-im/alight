import TarwinTaskCore
import Testing

private func storeLaunchReferenceUInt32(_ value: UInt32, into output: inout [UInt8], at offset: Int) {
  output[offset] = UInt8(truncatingIfNeeded: value)
  output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
  output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
  output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
}

private func storeLaunchReferenceUInt64(_ value: UInt64, into output: inout [UInt8], at offset: Int) {
  storeLaunchReferenceUInt32(UInt32(truncatingIfNeeded: value), into: &output, at: offset)
  storeLaunchReferenceUInt32(UInt32(truncatingIfNeeded: value >> 32), into: &output, at: offset + 4)
}

private func launchOptionsWire(
  nameAddress: UInt64 = 0x1000,
  nameCount: UInt64 = 5,
  argumentsMemory: UInt64 = 71,
  initialEntriesAddress: UInt64 = 0x2000,
  initialEntryCount: UInt32 = 2,
  flags: UInt32 = ProcessLaunchOptionsContract.suspendedFlag
    | ProcessLaunchOptionsContract.inheritQoSFlag
    | ProcessLaunchOptionsContract.confinedFlag,
  job: UInt64 = 91,
  stackSize: UInt64 = 0,
  reserved: UInt64 = 0
) -> [UInt8] {
  var output = [UInt8](repeating: 0, count: ProcessLaunchOptionsWire.byteCount)
  storeLaunchReferenceUInt64(nameAddress, into: &output, at: 0)
  storeLaunchReferenceUInt64(nameCount, into: &output, at: 8)
  storeLaunchReferenceUInt64(argumentsMemory, into: &output, at: 16)
  storeLaunchReferenceUInt64(initialEntriesAddress, into: &output, at: 24)
  storeLaunchReferenceUInt32(initialEntryCount, into: &output, at: 32)
  storeLaunchReferenceUInt32(flags, into: &output, at: 36)
  storeLaunchReferenceUInt64(job, into: &output, at: 40)
  storeLaunchReferenceUInt64(stackSize, into: &output, at: 48)
  storeLaunchReferenceUInt64(reserved, into: &output, at: 56)
  return output
}

private func assessLaunchOptions(
  wire: [UInt8], name: [UInt8], defaultStackSize: UInt64 = 128 * 1024
) -> ProcessLaunchOptionsWireAssessment {
  wire.withUnsafeBytes { wireBytes in
    name.withUnsafeBytes { nameBytes in
      ProcessLaunchOptionsWire.assess(
        bytes: wireBytes, copiedName: nameBytes, defaultStackSize: defaultStackSize)
    }
  }
}

@Test func launchOptionsNormalizeFlagsDefaultsAndCopiedNameBytes() {
  let name: [UInt8] = [0x61, 0, 0xe2, 0x82, 0xac]
  let assessment = assessLaunchOptions(wire: launchOptionsWire(), name: name)
  guard case .valid(let options) = assessment else {
    Issue.record("valid launch options were refused: \(assessment)")
    return
  }
  #expect(
    options.name.byteCount == name.count
      && options.name.byte(at: 1) == 0
      && options.name.byte(at: 2) == 0xe2
      && options.argumentsMemory == 71
      && options.initialEntryCount == 2
      && options.startSuspended
      && options.inheritQoS
      && options.confined
      && options.job == 91
      && options.requestedStackBytes == 128 * 1024)
}

@Test func launchOptionsPreserveAnExplicitStackRequest() {
  let wire = launchOptionsWire(stackSize: 96 * 1024)
  let assessment = assessLaunchOptions(wire: wire, name: [1, 2, 3, 4, 5])
  var explicitStackMatches = false
  if case .valid(let options) = assessment {
    explicitStackMatches = options.requestedStackBytes == 96 * 1024
  }
  #expect(explicitStackMatches)
}

@Test func launchOptionsSelectMainThreadQoSExactlyFromInheritanceEvidence() {
  let inherited = assessLaunchOptions(wire: launchOptionsWire(), name: [1, 2, 3, 4, 5])
  guard case .valid(let inheriting) = inherited else {
    Issue.record("inheriting launch options were refused")
    return
  }
  #expect(inheriting.initialMainThreadQoS(callingThreadQoS: 4) == 4)
}

@Test func launchOptionsWithoutInheritanceSelectTheDefaultClass() {
  let wire = launchOptionsWire(flags: 0)
  let assessment = assessLaunchOptions(wire: wire, name: [1, 2, 3, 4, 5])
  guard case .valid(let options) = assessment else {
    Issue.record("noninheriting launch options were refused")
    return
  }
  #expect(options.initialMainThreadQoS(callingThreadQoS: 4) == 2)
}

@Test func launchOptionsRefuseMalformedInheritedQoSEvidence() {
  let assessment = assessLaunchOptions(wire: launchOptionsWire(), name: [1, 2, 3, 4, 5])
  guard case .valid(let options) = assessment else {
    Issue.record("valid launch options were refused")
    return
  }
  #expect(options.initialMainThreadQoS(callingThreadQoS: 6) == nil)
}

@Test func launchOptionsWireRefusesEveryMalformedFixedShape() {
  let name = [UInt8](repeating: 0x61, count: 5)
  #expect(
    assessLaunchOptions(wire: Array(launchOptionsWire().dropLast()), name: name)
      == .refused(.inexactByteCount(expected: 64, actual: 63)))
  #expect(
    assessLaunchOptions(wire: launchOptionsWire(nameCount: 65), name: name)
      == .refused(.nameTooLong(65)))
  #expect(
    assessLaunchOptions(wire: launchOptionsWire(nameAddress: 0), name: name)
      == .refused(.invalidNameAddress))
  #expect(
    assessLaunchOptions(wire: launchOptionsWire(), name: [1, 2, 3, 4])
      == .refused(.copiedNameCountMismatch(expected: 5, copied: 4)))
  #expect(
    assessLaunchOptions(wire: launchOptionsWire(), name: [1, 2, 0xc0, 0x80, 5])
      == .refused(.malformedNameUTF8))
  #expect(
    assessLaunchOptions(wire: launchOptionsWire(initialEntryCount: 257), name: name)
      == .refused(.tooManyInitialEntries(257)))
  #expect(
    assessLaunchOptions(wire: launchOptionsWire(initialEntriesAddress: 0), name: name)
      == .refused(.invalidInitialEntriesAddress))
  #expect(
    assessLaunchOptions(wire: launchOptionsWire(initialEntriesAddress: 0x2004), name: name)
      == .refused(.invalidInitialEntriesAddress))
  #expect(
    assessLaunchOptions(wire: launchOptionsWire(flags: 8), name: name)
      == .refused(.unknownFlags(8)))
  #expect(
    assessLaunchOptions(wire: launchOptionsWire(reserved: 1), name: name)
      == .refused(.nonzeroReserved))
  #expect(
    assessLaunchOptions(wire: launchOptionsWire(), name: name, defaultStackSize: 0)
      == .refused(.absentDefaultStack))
}

@Test func launchOptionsAcceptAnEmptyNameAndEntryListWithNullAddresses() {
  let wire = launchOptionsWire(
    nameAddress: 0, nameCount: 0, initialEntriesAddress: 0, initialEntryCount: 0,
    flags: 0, stackSize: 65_536)
  let assessment = assessLaunchOptions(wire: wire, name: [])
  guard case .valid(let options) = assessment else {
    Issue.record("empty launch options were refused")
    return
  }
  #expect(options.name.byteCount == 0 && options.initialEntryCount == 0)
}

@Test func launchOptionsValidateTheExactCopiedStartupEntryListBeforeHandleConsumption() {
  let assessment = assessLaunchOptions(wire: launchOptionsWire(), name: [1, 2, 3, 4, 5])
  guard case .valid(let options) = assessment else {
    Issue.record("valid launch options were refused")
    return
  }
  let entries = [
    ParentStartupEntry(tag: 9, rights: 0, handle: 501, sourceRights: 0xff),
    ParentStartupEntry(tag: 4096, rights: 3, handle: 502, sourceRights: 7),
  ]
  let outcome = entries.withUnsafeBufferPointer { buffer in
    options.validateCopiedInitialEntries(buffer)
  }
  #expect(outcome == .valid)
}

@Test func launchOptionsRefuseAStartupEntryListWhoseCountDiffersFromTheOptions() {
  let assessment = assessLaunchOptions(wire: launchOptionsWire(), name: [1, 2, 3, 4, 5])
  guard case .valid(let options) = assessment else {
    Issue.record("valid launch options were refused")
    return
  }
  let entries = [ParentStartupEntry(tag: 9, rights: 0, handle: 501, sourceRights: 0xff)]
  let outcome = entries.withUnsafeBufferPointer { buffer in
    options.validateCopiedInitialEntries(buffer)
  }
  #expect(outcome == .refused(.countMismatch(options: 2, copied: 1)))
}

@Test func launchOptionsRefuseReservedStartupAuthorityBeforeHandleConsumption() {
  let assessment = assessLaunchOptions(wire: launchOptionsWire(initialEntryCount: 1), name: [1, 2, 3, 4, 5])
  guard case .valid(let options) = assessment else {
    Issue.record("valid launch options were refused")
    return
  }
  let entries = [ParentStartupEntry(tag: 1, rights: 0, handle: 501, sourceRights: 0xff)]
  let outcome = entries.withUnsafeBufferPointer { buffer in
    options.validateCopiedInitialEntries(buffer)
  }
  #expect(outcome == .refused(.entries(.reservedTag(entry: 0, tag: 1))))
}

@Test func launchOptionsValidationStaysBoundedAtMaximumEntryCapacity() {
  let wire = launchOptionsWire(initialEntryCount: 256)
  let entries = (0..<256).map { index in
    ParentStartupEntry(
      tag: 4096 + UInt32(index), rights: index == 0 ? 0 : 1,
      handle: UInt64(1_000 + index), sourceRights: 1)
  }
  let name = [UInt8](repeating: 0x61, count: 5)
  measureKernelOperations {
    var validOptions = 0
    var validEntries = 0
    for _ in 0..<16 {
      guard case .valid(let options) = assessLaunchOptions(wire: wire, name: name) else { continue }
      validOptions += 1
      entries.withUnsafeBufferPointer { buffer in
        if options.validateCopiedInitialEntries(buffer) == .valid { validEntries += 1 }
      }
    }
    #expect(validOptions == 16)
    #expect(validEntries == 16)
  }
}
