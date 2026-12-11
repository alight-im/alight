import TarwinTaskCore
import Testing

private func storeLaunchReferenceUInt32(
  _ value: UInt32, into output: inout [UInt8], at offset: Int
) {
  output[offset] = UInt8(truncatingIfNeeded: value)
  output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
  output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
  output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
}

private func storeLaunchReferenceUInt64(
  _ value: UInt64, into output: inout [UInt8], at offset: Int
) {
  storeLaunchReferenceUInt32(UInt32(truncatingIfNeeded: value), into: &output, at: offset)
  storeLaunchReferenceUInt32(
    UInt32(truncatingIfNeeded: value >> 32), into: &output, at: offset + 4)
}

private func launchReferenceEntries(
  parentCount: Int = 2
) -> [(tag: UInt32, rights: UInt32, handle: UInt64)] {
  var entries: [(tag: UInt32, rights: UInt32, handle: UInt64)] = [
    (tag: 14, rights: 0, handle: 100),
    (tag: 13, rights: 0, handle: 101),
    (tag: 8, rights: 0, handle: 102),
  ]
  for index in 0..<parentCount {
    entries.append((tag: 4096 + UInt32(index), rights: UInt32(index), handle: UInt64(103 + index)))
  }
  return entries
}

private func launchRequestReferenceWire(
  id: UInt64 = 0x1122_3344_5566_7788,
  parentProcess: UInt64 = 0x2122_3344_5566_7788,
  parentJob: UInt64 = 0x3122_3344_5566_7788,
  flags: UInt32 = 7,
  stackSize: UInt64 = 0x4122_3344_5566_7788,
  name: [UInt8] = [0x61, 0, 0xe2, 0x82, 0xac],
  entries: [(tag: UInt32, rights: UInt32, handle: UInt64)] = launchReferenceEntries()
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 128 + entries.count * 16)
  storeLaunchReferenceUInt64(id, into: &bytes, at: 0)
  storeLaunchReferenceUInt64(parentProcess, into: &bytes, at: 8)
  storeLaunchReferenceUInt64(parentJob, into: &bytes, at: 16)
  storeLaunchReferenceUInt64(UInt64(flags) | UInt64(UInt32(entries.count)) << 32, into: &bytes, at: 24)
  storeLaunchReferenceUInt64(stackSize, into: &bytes, at: 32)
  storeLaunchReferenceUInt64(UInt64(name.count), into: &bytes, at: 40)
  for index in 0..<name.count {
    bytes[48 + index] = name[index]
  }
  for (entryIndex, entry) in entries.enumerated() {
    let at = 128 + entryIndex * 16
    storeLaunchReferenceUInt32(entry.tag, into: &bytes, at: at)
    storeLaunchReferenceUInt32(entry.rights, into: &bytes, at: at + 4)
    storeLaunchReferenceUInt64(entry.handle, into: &bytes, at: at + 8)
  }
  return bytes
}

private func launchDiagnosticName(_ bytes: [UInt8] = [0x61, 0, 0xe2, 0x82, 0xac]) -> ProcessDiagnosticName {
  bytes.withUnsafeBytes { raw in
    guard let name = ProcessDiagnosticName(raw) else {
      Issue.record("test reference name was malformed")
      return ProcessDiagnosticName()
    }
    return name
  }
}

private func launchHeader(
  entryCount: Int = 5,
  name: ProcessDiagnosticName = launchDiagnosticName()
) -> LaunchRequestHeaderWireRecord? {
  LaunchRequestHeaderWireRecord(
    id: 0x1122_3344_5566_7788,
    parentProcess: 0x2122_3344_5566_7788,
    parentJob: 0x3122_3344_5566_7788,
    flags: 7,
    stackSize: 0x4122_3344_5566_7788,
    name: name,
    entryCount: entryCount)
}

private func launchWireRecords(
  _ entries: [(tag: UInt32, rights: UInt32, handle: UInt64)]
) -> [LaunchRequestEntryWireRecord] {
  entries.map {
    LaunchRequestEntryWireRecord(tag: $0.tag, rights: $0.rights, handle: $0.handle)
  }
}

private func parseLaunchRequest(
  _ wire: [UInt8], capacity: Int = 259
) -> (outcome: LaunchRequestWireParseOutcome, entries: [LaunchRequestEntryWireRecord]) {
  var entries = [LaunchRequestEntryWireRecord](
    repeating: LaunchRequestEntryWireRecord(tag: 0, rights: 0, handle: 0), count: capacity)
  let outcome = wire.withUnsafeBytes { bytes in
    entries.withUnsafeMutableBufferPointer { output in
      LaunchRequestWire.parse(bytes: bytes, into: output)
    }
  }
  return (outcome, entries)
}

@Test func launchRequestWireMatchesTheKernelReferenceLayoutAndRoundtrips() {
  let referenceEntries = launchReferenceEntries()
  let wire = launchRequestReferenceWire(entries: referenceEntries)
  let parsed = parseLaunchRequest(wire)

  guard case .valid(let header) = parsed.outcome else {
    Issue.record("canonical launch request was refused: \(parsed.outcome)")
    return
  }
  #expect(header.id == 0x1122_3344_5566_7788)
  #expect(header.parentProcess == 0x2122_3344_5566_7788)
  #expect(header.parentJob == 0x3122_3344_5566_7788)
  #expect(header.flags == 7)
  #expect(header.stackSize == 0x4122_3344_5566_7788)
  #expect(header.name.byteCount == 5)
  #expect(header.name.byte(at: 1) == 0)
  #expect(header.name.byte(at: 4) == 0xac)
  #expect(header.entryCount == referenceEntries.count)
  #expect(parsed.entries[0].tag == 14 && parsed.entries[0].rights == 0)
  #expect(parsed.entries[3].tag == 4096 && parsed.entries[3].handle == 103)

  guard let writeHeader = launchHeader(entryCount: referenceEntries.count) else {
    Issue.record("valid launch header construction was refused")
    return
  }
  let records = launchWireRecords(referenceEntries)
  var encoded = [UInt8](repeating: 0xaa, count: wire.count)
  let outcome = records.withUnsafeBufferPointer { entries in
    encoded.withUnsafeMutableBytes { output in
      LaunchRequestWire.write(header: writeHeader, entries: entries, into: output)
    }
  }
  #expect(outcome == .written(byteCount: wire.count))
  #expect(encoded == wire)
}

@Test func launchRequestWireAcceptsEveryKernelEntryOrderingVariant() {
  let executable = (tag: UInt32(14), rights: UInt32(0), handle: UInt64(100))
  let job = (tag: UInt32(13), rights: UInt32(0), handle: UInt64(101))
  let arguments = (tag: UInt32(8), rights: UInt32(0), handle: UInt64(102))
  let parent = (tag: UInt32(9), rights: UInt32(3), handle: UInt64(103))
  var accepted = 0
  for entries in [
    [executable],
    [executable, job],
    [executable, arguments],
    [executable, job, arguments],
    [executable, job, arguments, parent],
    [executable, parent],
  ] {
    let wire = launchRequestReferenceWire(entries: entries)
    if case .valid = parseLaunchRequest(wire).outcome { accepted += 1 }
  }
  #expect(accepted == 6)
}

@Test func launchRequestWireRefusesMalformedShapeBeforeWritingEntries() {
  for byteCount in [0, 1, 127] {
    let parsed = parseLaunchRequest([UInt8](repeating: 0, count: byteCount))
    #expect(parsed.outcome == .refused(.shortHeader(actual: byteCount)))
  }

  var tooMany = launchRequestReferenceWire(entries: [launchReferenceEntries()[0]])
  storeLaunchReferenceUInt64(UInt64(260) << 32, into: &tooMany, at: 24)
  #expect(parseLaunchRequest(tooMany).outcome == .refused(.tooManyEntries(260)))

  let exact = launchRequestReferenceWire(entries: [launchReferenceEntries()[0]])
  #expect(
    parseLaunchRequest(Array(exact.dropLast())).outcome
      == .refused(.inexactByteCount(expected: 144, actual: 143)))
  #expect(
    parseLaunchRequest(exact + [0]).outcome
      == .refused(.inexactByteCount(expected: 144, actual: 145)))

  let small = parseLaunchRequest(exact, capacity: 0)
  #expect(small.outcome == .refused(.outputEntriesTooSmall(required: 1, actual: 0)))
  #expect(small.entries.isEmpty || (small.entries[0].tag == 0 && small.entries[0].handle == 0))

  let invalid = launchRequestReferenceWire(entries: [(tag: 9, rights: 0, handle: 100)])
  let refused = parseLaunchRequest(invalid)
  #expect(refused.outcome == .refused(.missingExecutable(entry: 0, tag: 9)))
  #expect(refused.entries[0].tag == 0 && refused.entries[0].handle == 0)
}

@Test func launchRequestWireRefusesMalformedFixedHeaderFacts() {
  var zeroID = launchRequestReferenceWire()
  storeLaunchReferenceUInt64(0, into: &zeroID, at: 0)
  #expect(parseLaunchRequest(zeroID).outcome == .refused(.invalidRequestID))

  var zeroProcess = launchRequestReferenceWire()
  storeLaunchReferenceUInt64(0, into: &zeroProcess, at: 8)
  #expect(parseLaunchRequest(zeroProcess).outcome == .refused(.invalidParentProcess))

  var zeroJob = launchRequestReferenceWire()
  storeLaunchReferenceUInt64(0, into: &zeroJob, at: 16)
  #expect(parseLaunchRequest(zeroJob).outcome == .refused(.invalidParentJob))

  var badFlags = launchRequestReferenceWire()
  storeLaunchReferenceUInt64(UInt64(8) | UInt64(UInt32(5)) << 32, into: &badFlags, at: 24)
  #expect(parseLaunchRequest(badFlags).outcome == .refused(.unknownFlags(8)))

  var longName = launchRequestReferenceWire()
  storeLaunchReferenceUInt64(65, into: &longName, at: 40)
  #expect(parseLaunchRequest(longName).outcome == .refused(.nameTooLong(65)))

  var malformedName = launchRequestReferenceWire(name: [0xc0, 0x80])
  let malformedOutcome = parseLaunchRequest(malformedName).outcome
  #expect(malformedOutcome == .refused(.malformedNameUTF8))

  malformedName = launchRequestReferenceWire()
  malformedName[48 + 5] = 1
  #expect(parseLaunchRequest(malformedName).outcome == .refused(.nonzeroNamePadding(offset: 53)))

  var reserved = launchRequestReferenceWire()
  reserved[112] = 1
  #expect(parseLaunchRequest(reserved).outcome == .refused(.nonzeroReserved(offset: 112)))
}

@Test func launchRequestWireRefusesInvalidEntryAuthorityFacts() {
  let executable = launchReferenceEntries()[0]
  let nonzeroKernelRights = [
    (tag: UInt32(14), rights: UInt32(1), handle: UInt64(100)),
  ]
  #expect(
    parseLaunchRequest(launchRequestReferenceWire(entries: nonzeroKernelRights)).outcome
      == .refused(.kernelEntryRightsNotZero(entry: 0, tag: 14)))

  let misorderedJob = [
    executable,
    (tag: UInt32(9), rights: UInt32(0), handle: UInt64(101)),
    (tag: UInt32(13), rights: UInt32(0), handle: UInt64(102)),
  ]
  #expect(
    parseLaunchRequest(launchRequestReferenceWire(entries: misorderedJob)).outcome
      == .refused(.misorderedKernelEntry(entry: 2, tag: 13)))

  let reserved = [
    executable,
    (tag: UInt32(12), rights: UInt32(0), handle: UInt64(101)),
  ]
  #expect(
    parseLaunchRequest(launchRequestReferenceWire(entries: reserved)).outcome
      == .refused(.reservedParentTag(entry: 1, tag: 12)))

  let zeroHandle = [
    executable,
    (tag: UInt32(9), rights: UInt32(0), handle: UInt64(0)),
  ]
  #expect(
    parseLaunchRequest(launchRequestReferenceWire(entries: zeroHandle)).outcome
      == .refused(.invalidHandle(entry: 1)))

  let duplicateTag = [
    executable,
    (tag: UInt32(4096), rights: UInt32(0), handle: UInt64(101)),
    (tag: UInt32(4096), rights: UInt32(1), handle: UInt64(102)),
  ]
  #expect(
    parseLaunchRequest(launchRequestReferenceWire(entries: duplicateTag)).outcome
      == .refused(.duplicateTag(entry: 2, firstEntry: 1, tag: 4096)))

  let duplicateHandle = [
    executable,
    (tag: UInt32(9), rights: UInt32(0), handle: UInt64(100)),
  ]
  #expect(
    parseLaunchRequest(launchRequestReferenceWire(entries: duplicateHandle)).outcome
      == .refused(.duplicateHandle(entry: 1, firstEntry: 0, handle: 100)))
}

@Test func launchRequestWireWriteValidatesEverythingBeforeByteOne() {
  guard let header = launchHeader(entryCount: 1) else {
    Issue.record("valid launch header construction was refused")
    return
  }
  let invalid = [LaunchRequestEntryWireRecord(tag: 9, rights: 0, handle: 100)]
  var output = [UInt8](repeating: 0xaa, count: 144)
  var outcome = invalid.withUnsafeBufferPointer { entries in
    output.withUnsafeMutableBytes { bytes in
      LaunchRequestWire.write(header: header, entries: entries, into: bytes)
    }
  }
  #expect(outcome == .refused(.missingExecutable(entry: 0, tag: 9)))
  #expect(output.allSatisfy { $0 == 0xaa })

  let valid = [LaunchRequestEntryWireRecord(tag: 14, rights: 0, handle: 100)]
  var short = [UInt8](repeating: 0xaa, count: 143)
  outcome = valid.withUnsafeBufferPointer { entries in
    short.withUnsafeMutableBytes { bytes in
      LaunchRequestWire.write(header: header, entries: entries, into: bytes)
    }
  }
  #expect(outcome == .refused(.outputTooSmall(required: 144, actual: 143)))
  #expect(short.allSatisfy { $0 == 0xaa })

  guard let mismatched = launchHeader(entryCount: 2) else {
    Issue.record("mismatched test header construction was refused")
    return
  }
  outcome = valid.withUnsafeBufferPointer { entries in
    output.withUnsafeMutableBytes { bytes in
      LaunchRequestWire.write(header: mismatched, entries: entries, into: bytes)
    }
  }
  #expect(outcome == .refused(.entryCountMismatch(header: 2, entries: 1)))
  #expect(output.allSatisfy { $0 == 0xaa })
}

@Test func launchRequestWireHeaderConstructionRejectsScalarAuthorityFacts() {
  let name = launchDiagnosticName()
  #expect(
    LaunchRequestHeaderWireRecord(
      id: 0, parentProcess: 1, parentJob: 1, flags: 0, stackSize: 0,
      name: name, entryCount: 1) == nil)
  #expect(
    LaunchRequestHeaderWireRecord(
      id: 1, parentProcess: 0, parentJob: 1, flags: 0, stackSize: 0,
      name: name, entryCount: 1) == nil)
  #expect(
    LaunchRequestHeaderWireRecord(
      id: 1, parentProcess: 1, parentJob: 0, flags: 0, stackSize: 0,
      name: name, entryCount: 1) == nil)
  #expect(
    LaunchRequestHeaderWireRecord(
      id: 1, parentProcess: 1, parentJob: 1, flags: 8, stackSize: 0,
      name: name, entryCount: 1) == nil)
  #expect(
    LaunchRequestHeaderWireRecord(
      id: 1, parentProcess: 1, parentJob: 1, flags: 0, stackSize: 0,
      name: name, entryCount: 0) == nil)
  #expect(
    LaunchRequestHeaderWireRecord(
      id: 1, parentProcess: 1, parentJob: 1, flags: 0, stackSize: 0,
      name: name, entryCount: 260) == nil)
}

@Test func launchRequestWireMaximumShapeRoundtripsAndStaysBounded() {
  var maximum: [(tag: UInt32, rights: UInt32, handle: UInt64)] = [
    (tag: 14, rights: 0, handle: 1),
    (tag: 13, rights: 0, handle: 2),
    (tag: 8, rights: 0, handle: 3),
  ]
  for index in 0..<256 {
    maximum.append((tag: 4096 + UInt32(index), rights: UInt32(index), handle: UInt64(4 + index)))
  }
  #expect(maximum.count == 259)
  let wire = launchRequestReferenceWire(entries: maximum)
  #expect(wire.count == LaunchRequestWire.maximumByteCount)
  guard let maximumHeader = launchHeader(entryCount: maximum.count) else {
    Issue.record("maximum launch header construction was refused")
    return
  }
  let maximumRecords = launchWireRecords(maximum)
  var encoded = [UInt8](repeating: 0xaa, count: wire.count)
  let writeOutcome = maximumRecords.withUnsafeBufferPointer { entries in
    encoded.withUnsafeMutableBytes { output in
      LaunchRequestWire.write(header: maximumHeader, entries: entries, into: output)
    }
  }
  #expect(writeOutcome == .written(byteCount: wire.count))
  #expect(encoded == wire)

  var records = [LaunchRequestEntryWireRecord](
    repeating: LaunchRequestEntryWireRecord(tag: 0, rights: 0, handle: 0), count: 259)
  measureKernelOperations {
    var valid = 0
    var handleSum: UInt64 = 0
    for _ in 0..<16 {
      let outcome = wire.withUnsafeBytes { bytes in
        records.withUnsafeMutableBufferPointer { output in
          LaunchRequestWire.parse(bytes: bytes, into: output)
        }
      }
      if case .valid(let header) = outcome {
        valid += 1
        handleSum &+= UInt64(header.entryCount) &+ records[258].handle
      }
    }
    #expect(valid == 16)
    #expect(handleSum == UInt64(16) * (259 + 259))
  }
}
