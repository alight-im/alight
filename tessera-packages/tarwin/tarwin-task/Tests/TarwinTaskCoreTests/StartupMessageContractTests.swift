import TarwinTaskCore
import Testing

private func startupTestKey(_ low: UInt64) -> ProcessKey128 {
  ProcessKey128(low: low, high: low + 1)
}

private func startupTestKeys() -> ProcessKeySet {
  ProcessKeySet(
    ia: startupTestKey(111), ib: startupTestKey(211), da: startupTestKey(311),
    db: startupTestKey(411), ga: startupTestKey(511))
}

private func startupTestContract(
  startupHandles: UInt32 = 2,
  isMain: Bool = false,
  signingSource: CodeSigningSource = .tessera,
  developerMode: Bool = false,
  taggingSubject: ProcessMemoryTaggingSubject = .application
) -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: .x64,
    identity: ProcessIdentity(
      application: 7, process: 8, team: 9, signingSource: signingSource,
      developerMode: developerMode, isMain: isMain),
    entitlements: 0x33, entitlementCeiling: 0xff,
    keys: startupTestKeys(), memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: taggingSubject,
    vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: .x64, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 1, upperBound: 200)!,
    bootstrapChannel: 55, startupHandles: startupHandles,
    launchResource: 77, addressSpace: 61, handleTable: 62,
    processHandle: 63, launcherChannel: 64)!
}

private func startupMessageBytes(
  entries: [(tag: UInt32, handleIndex: UInt32)],
  flags: UInt32 = 0,
  application: UInt64 = 7,
  process: UInt64 = 8,
  job: UInt64 = 22,
  magic: UInt32 = StartupMessageContract.magic,
  version: UInt32 = StartupMessageContract.version,
  reserved: UInt64 = 0,
  trailingBytes: Int = 0,
  declaredEntryCount: UInt32? = nil
) -> [UInt8] {
  var bytes = [UInt8](
    repeating: 0, count: StartupMessageContract.headerByteCount + entries.count * 8 + trailingBytes)
  func put32(_ value: UInt32, at offset: Int) {
    bytes[offset] = UInt8(truncatingIfNeeded: value)
    bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }
  func put64(_ value: UInt64, at offset: Int) {
    put32(UInt32(truncatingIfNeeded: value), at: offset)
    put32(UInt32(truncatingIfNeeded: value >> 32), at: offset + 4)
  }
  put32(magic, at: 0)
  put32(version, at: 4)
  put32(declaredEntryCount ?? UInt32(entries.count), at: 8)
  put32(flags, at: 12)
  put64(application, at: 16)
  put64(process, at: 24)
  put64(job, at: 32)
  put64(reserved, at: 40)
  for (index, entry) in entries.enumerated() {
    let at = StartupMessageContract.headerByteCount + index * 8
    put32(entry.tag, at: at)
    put32(entry.handleIndex, at: at + 4)
  }
  return bytes
}

private func assessWire(
  bytes: [UInt8], handles: [UInt64]
) -> StartupMessageWireAssessment {
  bytes.withUnsafeBytes { raw in
    handles.withUnsafeBufferPointer { handleBuffer in
      StartupMessageContract.validateWire(bytes: raw, handles: handleBuffer)
    }
  }
}

private func assessLaunch(
  bytes: [UInt8], handles: [UInt64], contract: ProcessLaunchContract,
  job: UInt64 = 22, channel: UInt64 = 55
) -> StartupMessageLaunchAssessment {
  bytes.withUnsafeBytes { raw in
    handles.withUnsafeBufferPointer { handleBuffer in
      StartupMessageContract.validateForLaunch(
        contract: contract, job: job, bytes: raw, handles: handleBuffer,
        channelInHandleTable: channel)
    }
  }
}

private func expectWireIssue(
  _ outcome: StartupMessageWireAssessment, _ expected: StartupMessageWireIssue,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  guard case .refused(let issue) = outcome else {
    Issue.record("expected wire refusal \(expected), got \(outcome)", sourceLocation: sourceLocation)
    return
  }
  #expect(issue == expected, sourceLocation: sourceLocation)
}

private func expectLaunchIssue(
  _ outcome: StartupMessageLaunchAssessment, _ expected: StartupMessageLaunchIssue,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  guard case .refused(let issue) = outcome else {
    Issue.record("expected launch refusal \(expected), got \(outcome)", sourceLocation: sourceLocation)
    return
  }
  #expect(issue == expected, sourceLocation: sourceLocation)
}

@Test func startupMessageWireValidationMatchesTheUserSideParserShape() {
  let entries: [(tag: UInt32, handleIndex: UInt32)] = [(9, 0), (10, 1), (4096, 2)]
  let bytes = startupMessageBytes(entries: entries)
  let handles: [UInt64] = [101, 102, 103]
  guard case .valid(let header) = assessWire(bytes: bytes, handles: handles) else {
    Issue.record("valid startup wire was refused")
    return
  }
  #expect(header.application == 7)
  #expect(header.process == 8)
  #expect(header.job == 22)
  #expect(header.entryCount == 3)

  expectWireIssue(
    assessWire(bytes: Array(bytes.dropLast()), handles: handles),
    .inexactByteCount(expected: bytes.count, actual: bytes.count - 1))
  expectWireIssue(
    assessWire(
      bytes: startupMessageBytes(entries: entries, trailingBytes: 1), handles: handles),
    .inexactByteCount(expected: bytes.count, actual: bytes.count + 1))
  expectWireIssue(
    assessWire(
      bytes: startupMessageBytes(entries: entries, magic: 0), handles: handles), .badMagic)
  expectWireIssue(
    assessWire(
      bytes: startupMessageBytes(entries: entries, version: 2), handles: handles),
    .unsupportedVersion(2))
  expectWireIssue(
    assessWire(
      bytes: startupMessageBytes(entries: entries, reserved: 1), handles: handles),
    .nonzeroReserved)
  expectWireIssue(
    assessWire(bytes: bytes, handles: Array(handles.dropLast())),
    .handleCountMismatch(entries: 3, handles: 2))
  expectWireIssue(
    assessWire(
      bytes: startupMessageBytes(entries: [(9, 0), (10, 3), (4096, 2)]), handles: handles),
    .handleIndexOutOfRange(entry: 1, index: 3))
  expectWireIssue(
    assessWire(
      bytes: startupMessageBytes(entries: [(9, 0), (10, 1), (4096, 1)]), handles: handles),
    .handleIndexReused(entry: 2, firstEntry: 1, index: 1))

  var oversized = startupMessageBytes(entries: [], declaredEntryCount: 65)
  oversized = Array(oversized.prefix(StartupMessageContract.headerByteCount))
  expectWireIssue(
    assessWire(bytes: oversized, handles: []), .tooManyEntries(65))
}

@Test func startupMessageLaunchValidationBindsIdentityFlagsTagsAndAuthority() {
  let contract = startupTestContract()
  let entries: [(tag: UInt32, handleIndex: UInt32)] = [(9, 0), (10, 1)]
  let handles: [UInt64] = [101, 102]
  let validBytes = startupMessageBytes(entries: entries)
  guard case .valid = assessLaunch(
    bytes: validBytes, handles: handles, contract: contract)
  else {
    Issue.record("valid launch startup message was refused")
    return
  }

  expectLaunchIssue(
    assessLaunch(
      bytes: startupMessageBytes(entries: entries, job: 23), handles: handles,
      contract: contract),
    .identityMismatch)
  expectLaunchIssue(
    assessLaunch(
      bytes: startupMessageBytes(entries: entries, application: 70), handles: handles,
      contract: contract),
    .identityMismatch)
  expectLaunchIssue(
    assessLaunch(
      bytes: validBytes, handles: handles, contract: contract, channel: 56),
    .authorityMismatch)
  expectLaunchIssue(
    assessLaunch(
      bytes: validBytes, handles: handles, contract: startupTestContract(startupHandles: 1)),
    .authorityMismatch)
  expectLaunchIssue(
    assessLaunch(
      bytes: startupMessageBytes(entries: entries, flags: 1 << 3), handles: handles,
      contract: contract),
    .unknownFlags(1 << 3))
  expectLaunchIssue(
    assessLaunch(
      bytes: startupMessageBytes(
        entries: entries, flags: StartupMessageContract.isMainProcessFlag),
      handles: handles, contract: contract),
    .identityMismatch)
  expectLaunchIssue(
    assessLaunch(
      bytes: startupMessageBytes(entries: [(9, 0), (9, 1)]), handles: handles,
      contract: contract),
    .duplicateTag(entry: 1, firstEntry: 0, tag: 9))
  expectLaunchIssue(
    assessLaunch(
      bytes: startupMessageBytes(entries: [(15, 0), (10, 1)]), handles: handles,
      contract: contract),
    .invalidTag(entry: 0, tag: 15))
  expectLaunchIssue(
    assessLaunch(
      bytes: startupMessageBytes(entries: [(4095, 0), (10, 1)]), handles: handles,
      contract: contract),
    .invalidTag(entry: 0, tag: 4095))
  expectLaunchIssue(
    assessLaunch(
      bytes: startupMessageBytes(entries: [(0, 0), (10, 1)]), handles: handles,
      contract: contract),
    .invalidTag(entry: 0, tag: 0))

  let mainContract = startupTestContract(isMain: true)
  guard case .valid = assessLaunch(
    bytes: startupMessageBytes(
      entries: entries, flags: StartupMessageContract.isMainProcessFlag),
    handles: handles, contract: mainContract)
  else {
    Issue.record("main-process startup flag did not match main launch identity")
    return
  }

  let development = startupTestContract(
    signingSource: .developer, developerMode: true, taggingSubject: .development)
  guard case .valid = assessLaunch(
    bytes: startupMessageBytes(
      entries: entries, flags: StartupMessageContract.debugImageFlag),
    handles: handles, contract: development)
  else {
    Issue.record("developer-signed startup was not validated as a debug image")
    return
  }
}

@Test func parentStartupEntriesCannotSmuggleReservedOrWidenedAuthority() {
  func assess(_ entries: [ParentStartupEntry]) -> ParentStartupEntriesAssessment {
    entries.withUnsafeBufferPointer { StartupMessageContract.validateParentEntries($0) }
  }
  func expectIssue(
    _ entries: [ParentStartupEntry], _ expected: ParentStartupEntriesIssue,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    guard case .refused(let issue) = assess(entries) else {
      Issue.record("expected parent-entry refusal \(expected)", sourceLocation: sourceLocation)
      return
    }
    #expect(issue == expected, sourceLocation: sourceLocation)
  }

  #expect(assess([
    ParentStartupEntry(tag: 9, rights: 0, handle: 91, sourceRights: 0xffff),
    ParentStartupEntry(tag: 10, rights: 0x5, handle: 92, sourceRights: 0x1f),
    ParentStartupEntry(tag: 4096, rights: 0, handle: 93, sourceRights: 0),
  ]) == .valid)

  for tag in [UInt32(1), 2, 3, 4, 5, 6, 7, 8, 12, 13, 14, 15, 16, 4095] {
    expectIssue(
      [ParentStartupEntry(tag: tag, rights: 0, handle: 91, sourceRights: .max)],
      .reservedTag(entry: 0, tag: tag))
  }
  expectIssue(
    [ParentStartupEntry(tag: 9, rights: 0, handle: 0, sourceRights: .max)],
    .invalidHandle(entry: 0))
  expectIssue(
    [ParentStartupEntry(tag: 9, rights: 0x20, handle: 91, sourceRights: 0x10)],
    .rightsWiden(entry: 0, requested: 0x20))
  expectIssue(
    [
      ParentStartupEntry(tag: 9, rights: 0, handle: 91, sourceRights: .max),
      ParentStartupEntry(tag: 9, rights: 0, handle: 92, sourceRights: .max),
    ],
    .duplicateTag(entry: 1, firstEntry: 0, tag: 9))
  expectIssue(
    [
      ParentStartupEntry(tag: 9, rights: 0, handle: 91, sourceRights: .max),
      ParentStartupEntry(tag: 10, rights: 0, handle: 91, sourceRights: .max),
    ],
    .duplicateHandle(entry: 1, firstEntry: 0, handle: 91))
  expectIssue(
    (0..<65).map { index in
      ParentStartupEntry(
        tag: 4096 + UInt32(index), rights: 0, handle: UInt64(100 + index), sourceRights: .max)
    },
    .tooManyEntries(65))
}

@Test func startupMessageAndParentEntryValidationStayBoundedAtMaximumCapacity() {
  let entries: [(tag: UInt32, handleIndex: UInt32)] = (0..<64).map { index in
    (tag: 4096 + UInt32(index), handleIndex: UInt32(63 - index))
  }
  let bytes = startupMessageBytes(entries: entries)
  let handles = (0..<64).map { UInt64(1_000 + $0) }
  let contract = startupTestContract(startupHandles: 64)
  let parentEntries = (0..<64).map { index in
    ParentStartupEntry(
      tag: 4096 + UInt32(index), rights: index == 0 ? 0 : 1,
      handle: UInt64(2_000 + index), sourceRights: 1)
  }

  measureKernelOperations {
    var acceptedMessages = 0
    for _ in 0..<128 {
      if case .valid = assessLaunch(
        bytes: bytes, handles: handles, contract: contract)
      {
        acceptedMessages += 1
      }
    }
    #expect(acceptedMessages == 128)

    var acceptedEntries = 0
    parentEntries.withUnsafeBufferPointer { buffer in
      for _ in 0..<128 {
        if StartupMessageContract.validateParentEntries(buffer) == .valid {
          acceptedEntries += 1
        }
      }
    }
    #expect(acceptedEntries == 128)
  }
}

private func startupTransferEvidence(
  entries: [StartupMessageAssemblyEntry], parents: [ParentStartupEntry]
) -> [StartupHandleTransferEvidence] {
  var evidence = [StartupHandleTransferEvidence](
    repeating: StartupHandleTransferEvidence(handle: 1, rights: 1), count: entries.count)
  for entry in entries {
    let handleIndex = Int(entry.handleIndex)
    guard handleIndex >= 0, handleIndex < evidence.count else { continue }
    if let parentEntry = entry.parentEntry, parentEntry >= 0, parentEntry < parents.count {
      let parent = parents[parentEntry]
      evidence[handleIndex] = StartupHandleTransferEvidence(
        handle: parent.handle, rights: StartupMessageContract.effectiveRights(of: parent))
    } else {
      evidence[handleIndex] = StartupHandleTransferEvidence(
        handle: UInt64(600 + handleIndex), rights: 1)
    }
  }
  return evidence
}

private func assembleStartupMessage(
  entries: [StartupMessageAssemblyEntry],
  parentEntries: [ParentStartupEntry],
  output: inout [UInt8],
  contract: ProcessLaunchContract,
  job: UInt64 = 22,
  channel: UInt64 = 55,
  handleCount: Int? = nil,
  transfers: [StartupHandleTransferEvidence]? = nil
) -> StartupMessageAssemblyOutcome {
  let evidence = transfers ?? startupTransferEvidence(entries: entries, parents: parentEntries)
  return entries.withUnsafeBufferPointer { assemblyEntries in
    parentEntries.withUnsafeBufferPointer { parents in
      evidence.withUnsafeBufferPointer { transferEvidence in
        output.withUnsafeMutableBytes { bytes in
          StartupMessageContract.assemble(
            contract: contract, job: job,
            entries: assemblyEntries, parentEntries: parents,
            transferEvidence: transferEvidence,
            handleCount: handleCount ?? entries.count,
            channelInHandleTable: channel,
            output: bytes)
        }
      }
    }
  }
}

private func startupAssemblyFixture()
  -> (entries: [StartupMessageAssemblyEntry], parents: [ParentStartupEntry])
{
  (
    entries: [
      StartupMessageAssemblyEntry(tag: 1, handleIndex: 0),
      StartupMessageAssemblyEntry(tag: 9, handleIndex: 2, parentEntry: 0),
      StartupMessageAssemblyEntry(tag: 4096, handleIndex: 3, parentEntry: 1),
      StartupMessageAssemblyEntry(tag: 8, handleIndex: 1),
    ],
    parents: [
      ParentStartupEntry(tag: 9, rights: 0, handle: 501, sourceRights: 0xffff),
      ParentStartupEntry(tag: 4096, rights: 0x5, handle: 502, sourceRights: 0x1f),
    ]
  )
}

private func expectAssemblyIssue(
  entries: [StartupMessageAssemblyEntry],
  parentEntries: [ParentStartupEntry],
  contract: ProcessLaunchContract,
  expected: StartupMessageAssemblyIssue,
  handleCount: Int? = nil,
  transfers: [StartupHandleTransferEvidence]? = nil,
  outputBytes: Int = StartupMessageContract.headerByteCount + 64 * 8,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  var output = [UInt8](repeating: 0xa5, count: outputBytes)
  let before = output
  let outcome = assembleStartupMessage(
    entries: entries, parentEntries: parentEntries, output: &output,
    contract: contract, handleCount: handleCount, transfers: transfers)
  guard case .refused(let issue) = outcome else {
    Issue.record("expected assembly refusal \(expected), got \(outcome)", sourceLocation: sourceLocation)
    return
  }
  #expect(issue == expected, sourceLocation: sourceLocation)
  #expect(output == before, sourceLocation: sourceLocation)
}

@Test func startupMessageAssemblyRoundTripsThroughLaunchValidation() {
  let contract = startupTestContract(startupHandles: 4, isMain: true)
  let fixture = startupAssemblyFixture()
  var output = [UInt8](
    repeating: 0xa5, count: StartupMessageContract.headerByteCount + 4 * 8 + 13)
  let outcome = assembleStartupMessage(
    entries: fixture.entries, parentEntries: fixture.parents,
    output: &output, contract: contract)
  guard case .written(let byteCount) = outcome else {
    Issue.record("canonical startup assembly was refused: \(outcome)")
    return
  }
  #expect(byteCount == StartupMessageContract.headerByteCount + 4 * 8)
  #expect(output.dropFirst(byteCount).allSatisfy { $0 == 0xa5 })

  let handles: [UInt64] = [901, 902, 903, 904]
  let exactBytes = Array(output[..<byteCount])
  guard case .valid(let header) = assessLaunch(
    bytes: exactBytes, handles: handles, contract: contract)
  else {
    Issue.record("assembled startup message did not pass launch validation")
    return
  }
  #expect(header.entryCount == 4)
  #expect(header.flags == StartupMessageContract.isMainProcessFlag)

  func wire32(_ at: Int) -> UInt32 {
    UInt32(exactBytes[at])
      | UInt32(exactBytes[at + 1]) << 8
      | UInt32(exactBytes[at + 2]) << 16
      | UInt32(exactBytes[at + 3]) << 24
  }
  for (index, entry) in fixture.entries.enumerated() {
    let at = StartupMessageContract.headerByteCount + index * 8
    #expect(wire32(at) == entry.tag)
    #expect(wire32(at + 4) == entry.handleIndex)
  }
  #expect(StartupMessageContract.effectiveRights(of: fixture.parents[0]) == 0xffff)
  #expect(StartupMessageContract.effectiveRights(of: fixture.parents[1]) == 0x5)
}

@Test func startupMessageAssemblyRefusesBeforeWritingAndBindsParentProvenance() {
  let contract = startupTestContract(startupHandles: 4)
  let fixture = startupAssemblyFixture()

  expectAssemblyIssue(
    entries: fixture.entries, parentEntries: fixture.parents, contract: contract,
    expected: .outputTooSmall(
      required: StartupMessageContract.headerByteCount + 4 * 8,
      actual: StartupMessageContract.headerByteCount + 4 * 8 - 1),
    outputBytes: StartupMessageContract.headerByteCount + 4 * 8 - 1)
  expectAssemblyIssue(
    entries: fixture.entries, parentEntries: fixture.parents, contract: contract,
    expected: .authorityMismatch, handleCount: 3)

  var invalidTag = fixture.entries
  invalidTag[0] = StartupMessageAssemblyEntry(tag: 15, handleIndex: 0)
  expectAssemblyIssue(
    entries: invalidTag, parentEntries: fixture.parents, contract: contract,
    expected: .invalidTag(entry: 0, tag: 15))

  var duplicateTag = fixture.entries
  duplicateTag[2] = StartupMessageAssemblyEntry(tag: 9, handleIndex: 3)
  expectAssemblyIssue(
    entries: duplicateTag, parentEntries: fixture.parents, contract: contract,
    expected: .duplicateTag(entry: 2, firstEntry: 1, tag: 9))

  var reusedHandle = fixture.entries
  reusedHandle[3] = StartupMessageAssemblyEntry(tag: 8, handleIndex: 0)
  expectAssemblyIssue(
    entries: reusedHandle, parentEntries: fixture.parents, contract: contract,
    expected: .handleIndexReused(entry: 3, firstEntry: 0, index: 0))

  var outOfRange = fixture.entries
  outOfRange[0] = StartupMessageAssemblyEntry(tag: 1, handleIndex: 4)
  expectAssemblyIssue(
    entries: outOfRange, parentEntries: fixture.parents, contract: contract,
    expected: .handleIndexOutOfRange(entry: 0, index: 4))

  var missingParent = fixture.entries
  missingParent[1] = StartupMessageAssemblyEntry(tag: 9, handleIndex: 2)
  expectAssemblyIssue(
    entries: missingParent, parentEntries: fixture.parents, contract: contract,
    expected: .parentEntryMissing(parentEntry: 0, tag: 9))

  var badReference = fixture.entries
  badReference[1] = StartupMessageAssemblyEntry(tag: 9, handleIndex: 2, parentEntry: 2)
  expectAssemblyIssue(
    entries: badReference, parentEntries: fixture.parents, contract: contract,
    expected: .parentReferenceOutOfRange(entry: 1, parentEntry: 2))

  var mismatchedReference = fixture.entries
  mismatchedReference[1] = StartupMessageAssemblyEntry(tag: 9, handleIndex: 2, parentEntry: 1)
  expectAssemblyIssue(
    entries: mismatchedReference, parentEntries: fixture.parents, contract: contract,
    expected: .parentTagMismatch(entry: 1, parentEntry: 1, messageTag: 9, parentTag: 4096))

  var reusedParent = fixture.entries
  reusedParent[2] = StartupMessageAssemblyEntry(tag: 9, handleIndex: 3, parentEntry: 0)
  expectAssemblyIssue(
    entries: reusedParent, parentEntries: fixture.parents, contract: contract,
    expected: .parentReferenceReused(entry: 2, firstEntry: 1, parentEntry: 0))

  let wideningParents = [
    ParentStartupEntry(tag: 9, rights: 0x20, handle: 501, sourceRights: 0x10),
    fixture.parents[1],
  ]
  expectAssemblyIssue(
    entries: fixture.entries, parentEntries: wideningParents, contract: contract,
    expected: .parentEntries(.rightsWiden(entry: 0, requested: 0x20)))

  var transfers = startupTransferEvidence(entries: fixture.entries, parents: fixture.parents)
  expectAssemblyIssue(
    entries: fixture.entries, parentEntries: fixture.parents, contract: contract,
    expected: .transferCountMismatch(handles: 4, transfers: 3),
    transfers: Array(transfers.dropLast()))

  transfers[0] = StartupHandleTransferEvidence(handle: 0, rights: 1)
  expectAssemblyIssue(
    entries: fixture.entries, parentEntries: fixture.parents, contract: contract,
    expected: .invalidTransferHandle(handle: 0), transfers: transfers)

  transfers = startupTransferEvidence(entries: fixture.entries, parents: fixture.parents)
  transfers[2] = StartupHandleTransferEvidence(handle: 999, rights: 0xffff)
  expectAssemblyIssue(
    entries: fixture.entries, parentEntries: fixture.parents, contract: contract,
    expected: .parentTransferHandleMismatch(
      parentEntry: 0, handleIndex: 2, expected: 501, actual: 999),
    transfers: transfers)

  transfers = startupTransferEvidence(entries: fixture.entries, parents: fixture.parents)
  transfers[3] = StartupHandleTransferEvidence(handle: 502, rights: 4)
  expectAssemblyIssue(
    entries: fixture.entries, parentEntries: fixture.parents, contract: contract,
    expected: .parentTransferRightsMismatch(
      parentEntry: 1, handleIndex: 3, expected: 5, actual: 4),
    transfers: transfers)
}

@Test func startupMessageAssemblyStaysBoundedAtMaximumCapacity() {
  let contract = startupTestContract(startupHandles: 64)
  let parents = (0..<64).map { index in
    ParentStartupEntry(
      tag: 4096 + UInt32(index), rights: index == 0 ? 0 : 1,
      handle: UInt64(2_000 + index), sourceRights: 1)
  }
  let entries = (0..<64).map { index in
    StartupMessageAssemblyEntry(
      tag: 4096 + UInt32(index), handleIndex: UInt32(63 - index), parentEntry: index)
  }
  var output = [UInt8](
    repeating: 0, count: StartupMessageContract.headerByteCount + 64 * 8)
  let handles = (0..<64).map { UInt64(1_000 + $0) }
  let transfers = startupTransferEvidence(entries: entries, parents: parents)

  measureKernelOperations {
    var written = 0
    var accepted = 0
    for _ in 0..<128 {
      if case .written(let byteCount) = assembleStartupMessage(
        entries: entries, parentEntries: parents, output: &output,
        contract: contract, transfers: transfers)
      {
        written += 1
        if byteCount == output.count,
          case .valid = assessLaunch(bytes: output, handles: handles, contract: contract)
        {
          accepted += 1
        }
      }
    }
    #expect(written == 128)
    #expect(accepted == 128)
  }
}

private func storeParentEntryReferenceUInt32(
  _ value: UInt32, into output: inout [UInt8], at offset: Int
) {
  output[offset] = UInt8(truncatingIfNeeded: value)
  output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
  output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
  output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
}

private func storeParentEntryReferenceUInt64(
  _ value: UInt64, into output: inout [UInt8], at offset: Int
) {
  storeParentEntryReferenceUInt32(UInt32(truncatingIfNeeded: value), into: &output, at: offset)
  storeParentEntryReferenceUInt32(
    UInt32(truncatingIfNeeded: value >> 32), into: &output, at: offset + 4)
}

private func parentEntryReferenceWire(
  _ entries: [(tag: UInt32, rights: UInt32, handle: UInt64)]
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: entries.count * 16)
  for (index, entry) in entries.enumerated() {
    let at = index * 16
    storeParentEntryReferenceUInt32(entry.tag, into: &bytes, at: at)
    storeParentEntryReferenceUInt32(entry.rights, into: &bytes, at: at + 4)
    storeParentEntryReferenceUInt64(entry.handle, into: &bytes, at: at + 8)
  }
  return bytes
}

private func parseParentEntryRecords(
  _ bytes: [UInt8], capacity: Int = 256
) -> (outcome: ParentStartupEntryWireParseOutcome, records: [ParentStartupEntryWireRecord]) {
  var records = [ParentStartupEntryWireRecord](
    repeating: ParentStartupEntryWireRecord(tag: 0, rights: 0, handle: 0), count: capacity)
  let outcome = bytes.withUnsafeBytes { raw in
    records.withUnsafeMutableBufferPointer { output in
      StartupMessageContract.parseParentEntryWire(bytes: raw, into: output)
    }
  }
  return (outcome, records)
}

@Test func parentStartupEntryWireDecodesTheReferenceLayoutAndRoundtrips() {
  let wire = parentEntryReferenceWire([
    (tag: 9, rights: 0, handle: 0x1122_3344_5566_7788),
    (tag: 4096, rights: 0xffff_ffff, handle: 0x2122_3344_5566_7788),
  ])
  let parsed = parseParentEntryRecords(wire)
  #expect(parsed.outcome == .written(count: 2))
  #expect(parsed.records[0].tag == 9)
  #expect(parsed.records[0].rights == 0)
  #expect(parsed.records[0].handle == 0x1122_3344_5566_7788)
  #expect(parsed.records[1].tag == 4096)
  #expect(parsed.records[1].rights == 0xffff_ffff)
  #expect(parsed.records[1].handle == 0x2122_3344_5566_7788)

  let records = Array(parsed.records.prefix(2))
  var encoded = [UInt8](repeating: 0xaa, count: wire.count)
  let written = records.withUnsafeBufferPointer { entries in
    encoded.withUnsafeMutableBytes { output in
      StartupMessageContract.writeParentEntryWire(entries, into: output)
    }
  }
  #expect(written)
  #expect(encoded == wire)
}

@Test func parentStartupEntryWireTreatsAnEmptyVectorAsExactInput() {
  let parsed = parseParentEntryRecords([], capacity: 0)
  #expect(parsed.outcome == .written(count: 0))

  var output = [UInt8](repeating: 0xaa, count: 4)
  let empty = [ParentStartupEntryWireRecord]()
  let written = empty.withUnsafeBufferPointer { entries in
    output.withUnsafeMutableBytes { bytes in
      StartupMessageContract.writeParentEntryWire(entries, into: bytes)
    }
  }
  #expect(written)
  #expect(output.allSatisfy { $0 == 0xaa })
}

@Test func parentStartupEntryValidationOnlyAcceptsWithoutDecoding() {
  let wire = parentEntryReferenceWire([
    (tag: 9, rights: 0, handle: 77),
    (tag: 4096, rights: 3, handle: 78),
  ])
  let outcome = wire.withUnsafeBytes { bytes in
    StartupMessageContract.validateParentEntryWire(bytes: bytes)
  }
  #expect(outcome == .valid(count: 2))
}

@Test func parentStartupEntryValidationOnlyRefusesDuplicateAuthority() {
  let duplicateTag = parentEntryReferenceWire([
    (tag: 9, rights: 0, handle: 77),
    (tag: 9, rights: 0, handle: 78),
  ])
  let duplicateHandle = parentEntryReferenceWire([
    (tag: 9, rights: 0, handle: 77),
    (tag: 4096, rights: 0, handle: 77),
  ])
  let tagOutcome = duplicateTag.withUnsafeBytes { bytes in
    StartupMessageContract.validateParentEntryWire(bytes: bytes)
  }
  let handleOutcome = duplicateHandle.withUnsafeBytes { bytes in
    StartupMessageContract.validateParentEntryWire(bytes: bytes)
  }
  #expect(tagOutcome == .refused(.duplicateTag(entry: 1, firstEntry: 0, tag: 9)))
  #expect(handleOutcome == .refused(.duplicateHandle(entry: 1, firstEntry: 0, handle: 77)))
}

@Test func parentStartupEntryWireAcceptsEveryParentSuppliableTagBoundary() {
  for tag: UInt32 in [9, 10, 11, 4096, UInt32.max] {
    let wire = parentEntryReferenceWire([(tag: tag, rights: 0, handle: 77)])
    #expect(parseParentEntryRecords(wire).outcome == .written(count: 1))
  }
  for tag: UInt32 in [0, 1, 8, 12, 15, 4095] {
    let wire = parentEntryReferenceWire([(tag: tag, rights: 0, handle: 77)])
    #expect(
      parseParentEntryRecords(wire).outcome
        == .refused(.reservedTag(entry: 0, tag: tag)))
  }
}

@Test func parentStartupEntryWireRefusesMalformedShapeBeforeWriting() {
  for byteCount in [1, 15, 17, 31] {
    let parsed = parseParentEntryRecords([UInt8](repeating: 0, count: byteCount))
    #expect(parsed.outcome == .refused(.inexactByteCount(actual: byteCount)))
  }

  let oversized = [UInt8](repeating: 0, count: 257 * 16)
  #expect(parseParentEntryRecords(oversized).outcome == .refused(.tooManyEntries(257)))

  let twoEntries = parentEntryReferenceWire([
    (tag: 9, rights: 0, handle: 1),
    (tag: 10, rights: 0, handle: 2),
  ])
  let small = parseParentEntryRecords(twoEntries, capacity: 1)
  #expect(small.outcome == .refused(.outputTooSmall(required: 2, actual: 1)))
  #expect(small.records[0].tag == 0 && small.records[0].handle == 0)

  let invalidSecond = parentEntryReferenceWire([
    (tag: 9, rights: 0, handle: 1),
    (tag: 12, rights: 0, handle: 2),
  ])
  let refused = parseParentEntryRecords(invalidSecond)
  #expect(refused.outcome == .refused(.reservedTag(entry: 1, tag: 12)))
  #expect(refused.records[0].tag == 0 && refused.records[1].tag == 0)
}

@Test func parentStartupEntryWireRefusesInvalidAndDuplicatedAuthorityFacts() {
  let zeroHandle = parentEntryReferenceWire([(tag: 9, rights: 0, handle: 0)])
  #expect(parseParentEntryRecords(zeroHandle).outcome == .refused(.invalidHandle(entry: 0)))

  let duplicateTag = parentEntryReferenceWire([
    (tag: 9, rights: 0, handle: 1),
    (tag: 10, rights: 0, handle: 2),
    (tag: 9, rights: 0, handle: 3),
  ])
  #expect(
    parseParentEntryRecords(duplicateTag).outcome
      == .refused(.duplicateTag(entry: 2, firstEntry: 0, tag: 9)))

  let duplicateHandle = parentEntryReferenceWire([
    (tag: 9, rights: 0, handle: 77),
    (tag: 10, rights: 0, handle: 78),
    (tag: 4096, rights: 0, handle: 77),
  ])
  #expect(
    parseParentEntryRecords(duplicateHandle).outcome
      == .refused(.duplicateHandle(entry: 2, firstEntry: 0, handle: 77)))
}

@Test func parentStartupEntryWireWriteIsValidationFirstAndNeverPartial() {
  let invalid = [
    ParentStartupEntryWireRecord(tag: 12, rights: 0, handle: 1),
  ]
  var output = [UInt8](repeating: 0xaa, count: 32)
  var written = invalid.withUnsafeBufferPointer { entries in
    output.withUnsafeMutableBytes { bytes in
      StartupMessageContract.writeParentEntryWire(entries, into: bytes)
    }
  }
  #expect(!written)
  #expect(output.allSatisfy { $0 == 0xaa })

  let duplicates = [
    ParentStartupEntryWireRecord(tag: 9, rights: 0, handle: 1),
    ParentStartupEntryWireRecord(tag: 10, rights: 0, handle: 1),
  ]
  written = duplicates.withUnsafeBufferPointer { entries in
    output.withUnsafeMutableBytes { bytes in
      StartupMessageContract.writeParentEntryWire(entries, into: bytes)
    }
  }
  #expect(!written)
  #expect(output.allSatisfy { $0 == 0xaa })

  let valid = [
    ParentStartupEntryWireRecord(tag: 9, rights: 0, handle: 1),
    ParentStartupEntryWireRecord(tag: 10, rights: 0, handle: 2),
  ]
  var short = [UInt8](repeating: 0xaa, count: 31)
  written = valid.withUnsafeBufferPointer { entries in
    short.withUnsafeMutableBytes { bytes in
      StartupMessageContract.writeParentEntryWire(entries, into: bytes)
    }
  }
  #expect(!written)
  #expect(short.allSatisfy { $0 == 0xaa })
}

@Test func parentStartupEntryWireCompositionAttachesRightsAfterExactDecode() {
  let wire = parentEntryReferenceWire([
    (tag: 9, rights: 0b0101, handle: 501),
    (tag: 4096, rights: 0, handle: 502),
  ])
  let parsed = parseParentEntryRecords(wire)
  guard case .written(let count) = parsed.outcome, count == 2 else {
    Issue.record("valid parent-entry wire was refused")
    return
  }
  let attached = [
    parsed.records[0].attachingSourceRights(0b1111),
    parsed.records[1].attachingSourceRights(0b1000),
  ]
  let assessment = attached.withUnsafeBufferPointer { entries in
    StartupMessageContract.validateParentEntries(entries)
  }
  #expect(assessment == .valid)
  #expect(StartupMessageContract.effectiveRights(of: attached[0]) == 0b0101)
  #expect(StartupMessageContract.effectiveRights(of: attached[1]) == 0b1000)
}

@Test func parentStartupEntryWireDecodeStaysBoundedAtMaximumCapacity() {
  let entries = (0..<256).map { index in
    (tag: 4096 + UInt32(index), rights: UInt32(index), handle: UInt64(1_000 + index))
  }
  let wire = parentEntryReferenceWire(entries)
  var records = [ParentStartupEntryWireRecord](
    repeating: ParentStartupEntryWireRecord(tag: 0, rights: 0, handle: 0), count: 256)
  measureKernelOperations {
    var decodedEntries = 0
    var handleSum: UInt64 = 0
    for _ in 0..<16 {
      let outcome = wire.withUnsafeBytes { raw in
        records.withUnsafeMutableBufferPointer { output in
          StartupMessageContract.parseParentEntryWire(bytes: raw, into: output)
        }
      }
      if case .written(let count) = outcome {
        decodedEntries += count
        handleSum &+= records[255].handle
      }
    }
    #expect(decodedEntries == 16 * 256)
    #expect(handleSum == UInt64(16) * 1_255)
  }
}

@Test func launchParentEntryValidationUsesTheLaunchInputCapacity() {
  let sixtyFive = (0..<65).map { index in
    ParentStartupEntry(
      tag: 4096 + UInt32(index), rights: 0, handle: UInt64(100 + index), sourceRights: .max)
  }
  let launchOutcome = sixtyFive.withUnsafeBufferPointer { entries in
    StartupMessageContract.validateLaunchParentEntries(entries)
  }
  let messageOutcome = sixtyFive.withUnsafeBufferPointer { entries in
    StartupMessageContract.validateParentEntries(entries)
  }
  #expect(launchOutcome == .valid)
  #expect(messageOutcome == .refused(.tooManyEntries(65)))

  let twoHundredFiftySeven = (0..<257).map { index in
    ParentStartupEntry(
      tag: 4096 + UInt32(index), rights: 0, handle: UInt64(100 + index), sourceRights: .max)
  }
  let refused = twoHundredFiftySeven.withUnsafeBufferPointer { entries in
    StartupMessageContract.validateLaunchParentEntries(entries)
  }
  #expect(refused == .refused(.tooManyEntries(257)))
}
