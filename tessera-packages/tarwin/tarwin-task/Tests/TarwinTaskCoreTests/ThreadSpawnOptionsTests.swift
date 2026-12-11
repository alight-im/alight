import TarwinTaskCore
import Testing

@Test func spawnOptionsNormalizeWireDefaultsAndCopyTheDiagnosticName() {
  let bytes: [UInt8] = [0x61, 0, 0xe2, 0x82, 0xac]
  bytes.withUnsafeBytes { raw in
    let options = ThreadSpawnOptionsContract(
      isa: .aarch64, stackSize: 0, guardSize: 0, qos: 4,
      flags: ThreadSpawnOptionsContract.detachedFlag, name: raw,
      defaultStackSize: 128 * 1024)
    #expect(
      options?.requestedStackBytes == 128 * 1024
        && options?.requestedGuardBytes == TaskISA.aarch64.pageSize
        && options?.qos == 4
        && options?.detached == true
        && options?.name.byteCount == bytes.count
        && options?.name.byte(at: 0) == 0x61
        && options?.name.byte(at: 1) == 0
        && options?.name.byte(at: 4) == 0xac)
  }
}

@Test func spawnOptionsLayoutRaisesTheDefaultGuardToTheArchitecturalFloor() {
  let options = ThreadSpawnOptionsContract(
    isa: .x64, stackSize: 65_536, guardSize: 0, qos: 2, flags: 0,
    name: UnsafeRawBufferPointer(start: nil, count: 0), defaultStackSize: 128 * 1024)
  #expect(options?.layout()?.userGuardBytes == 64 * 1024)
}

@Test func spawnOptionsRefuseMalformedUTF8RatherThanTruncatingIt() {
  let overlong: [UInt8] = [0xc0, 0x80]
  let refused = overlong.withUnsafeBytes { raw in
    ThreadSpawnOptionsContract(
      isa: .aarch64, stackSize: 65_536, guardSize: 65_536, qos: 2, flags: 0,
      name: raw, defaultStackSize: 128 * 1024)
  }
  #expect(refused == nil)
}

@Test func spawnOptionsRefuseTruncatedUTF8() {
  let truncated: [UInt8] = [0xe2, 0x82]
  let refused = truncated.withUnsafeBytes { raw in
    ThreadSpawnOptionsContract(
      isa: .aarch64, stackSize: 65_536, guardSize: 65_536, qos: 2, flags: 0,
      name: raw, defaultStackSize: 128 * 1024)
  }
  #expect(refused == nil)
}

@Test func spawnOptionsRefuseUnknownFlagsAndClassesBeforeAnyLayout() {
  let empty = UnsafeRawBufferPointer(start: nil, count: 0)
  let badFlag = ThreadSpawnOptionsContract(
    isa: .aarch64, stackSize: 65_536, guardSize: 65_536, qos: 2, flags: 2,
    name: empty, defaultStackSize: 128 * 1024)
  let badQoS = ThreadSpawnOptionsContract(
    isa: .aarch64, stackSize: 65_536, guardSize: 65_536, qos: 6, flags: 0,
    name: empty, defaultStackSize: 128 * 1024)
  #expect(badFlag == nil && badQoS == nil)
}

@Test func spawnOptionsRefuseAnAbsentDefaultStack() {
  let empty = UnsafeRawBufferPointer(start: nil, count: 0)
  let options = ThreadSpawnOptionsContract(
    isa: .aarch64, stackSize: 0, guardSize: 65_536, qos: 2, flags: 0,
    name: empty, defaultStackSize: 0)
  #expect(options == nil)
}

@Test func diagnosticNamesUseByteCountNotNulTermination() {
  let bytes: [UInt8] = [0x61, 0, 0x62]
  bytes.withUnsafeBytes { raw in
    let name = ThreadDiagnosticName(raw)
    #expect(name?.byteCount == 3 && name?.byte(at: 1) == 0 && name?.byte(at: 2) == 0x62)
  }
}

private func storeSpawnReferenceUInt32(_ value: UInt32, into output: inout [UInt8], at offset: Int) {
  output[offset] = UInt8(truncatingIfNeeded: value)
  output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
  output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
  output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
}

private func storeSpawnReferenceUInt64(_ value: UInt64, into output: inout [UInt8], at offset: Int) {
  storeSpawnReferenceUInt32(UInt32(truncatingIfNeeded: value), into: &output, at: offset)
  storeSpawnReferenceUInt32(UInt32(truncatingIfNeeded: value >> 32), into: &output, at: offset + 4)
}

private func spawnOptionsWire(
  stackSize: UInt64 = 96 * 1024,
  guardSize: UInt64 = 64 * 1024,
  qos: UInt32 = 2,
  flags: UInt32 = 0,
  nameAddress: UInt64 = 0,
  nameCount: UInt64 = 0
) -> [UInt8] {
  var output = [UInt8](repeating: 0, count: ThreadSpawnOptionsWire.byteCount)
  storeSpawnReferenceUInt64(stackSize, into: &output, at: 0)
  storeSpawnReferenceUInt64(guardSize, into: &output, at: 8)
  storeSpawnReferenceUInt32(qos, into: &output, at: 16)
  storeSpawnReferenceUInt32(flags, into: &output, at: 20)
  storeSpawnReferenceUInt64(nameAddress, into: &output, at: 24)
  storeSpawnReferenceUInt64(nameCount, into: &output, at: 32)
  return output
}

private func parseSpawnOptions(_ wire: [UInt8]) -> ThreadSpawnOptionsWireParseAssessment {
  wire.withUnsafeBytes { bytes in
    ThreadSpawnOptionsWire.parse(bytes)
  }
}

private func assessSpawnOptions(
  _ wire: [UInt8],
  copiedName: [UInt8] = [],
  isa: TaskISA = .aarch64,
  defaultStackSize: UInt64 = 128 * 1024
) -> ThreadSpawnOptionsWireAssessment {
  wire.withUnsafeBytes { fixed in
    copiedName.withUnsafeBytes { name in
      ThreadSpawnOptionsWire.assess(
        bytes: fixed,
        copiedName: name,
        isa: isa,
        defaultStackSize: defaultStackSize)
    }
  }
}

@Test func threadSpawnOptionsWireMatchesTheVersionOneReferenceLayout() {
  let wire = spawnOptionsWire(
    stackSize: 0x1122_3344_5566_7788,
    guardSize: 0x2122_3344_5566_7788,
    qos: 5,
    flags: ThreadSpawnOptionsContract.detachedFlag,
    nameAddress: 0x3122_3344_5566_7788,
    nameCount: 64)

  guard case .valid(let request) = parseSpawnOptions(wire) else {
    Issue.record("canonical thread-spawn options were refused")
    return
  }
  #expect(request.stackSize == 0x1122_3344_5566_7788)
  #expect(request.guardSize == 0x2122_3344_5566_7788)
  #expect(request.qos == 5)
  #expect(request.flags == ThreadSpawnOptionsContract.detachedFlag)
  #expect(request.nameAddress == 0x3122_3344_5566_7788)
  #expect(request.nameCount == 64)

  var encoded = [UInt8](repeating: 0xaa, count: ThreadSpawnOptionsWire.byteCount)
  let written = encoded.withUnsafeMutableBytes { output in
    ThreadSpawnOptionsWire.write(request, into: output)
  }
  #expect(written)
  #expect(encoded == wire)
}

@Test func threadSpawnOptionsWireNormalizationCopiesTheExactNameAndResolvesDefaults() {
  let name: [UInt8] = [0x61, 0, 0xe2, 0x82, 0xac]
  let wire = spawnOptionsWire(
    stackSize: 0,
    guardSize: 0,
    qos: 4,
    flags: ThreadSpawnOptionsContract.detachedFlag,
    nameAddress: 0x1000,
    nameCount: UInt64(name.count))
  let assessment = assessSpawnOptions(wire, copiedName: name, isa: .x64)

  guard case .valid(let options) = assessment else {
    Issue.record("valid thread-spawn options were refused: \(assessment)")
    return
  }
  #expect(options.requestedStackBytes == 128 * 1024)
  #expect(options.requestedGuardBytes == TaskISA.x64.pageSize)
  #expect(options.qos == 4)
  #expect(options.detached)
  #expect(options.name.byteCount == name.count)
  #expect(options.name.byte(at: 1) == 0)
  #expect(options.name.byte(at: 4) == 0xac)
}

@Test func threadSpawnOptionsWireRefusesMalformedFixedInput() {
  #expect(
    parseSpawnOptions(Array(spawnOptionsWire().dropLast()))
      == .refused(.inexactByteCount(expected: 40, actual: 39)))
  #expect(
    parseSpawnOptions(spawnOptionsWire() + [0])
      == .refused(.inexactByteCount(expected: 40, actual: 41)))
  #expect(parseSpawnOptions(spawnOptionsWire(qos: 6)) == .refused(.qosOutOfRange(6)))
  #expect(parseSpawnOptions(spawnOptionsWire(flags: 2)) == .refused(.unknownFlags(2)))
  #expect(
    parseSpawnOptions(spawnOptionsWire(nameAddress: 1, nameCount: 65))
      == .refused(.nameTooLong(65)))
  #expect(
    parseSpawnOptions(spawnOptionsWire(nameAddress: 0, nameCount: 1))
      == .refused(.invalidNameAddress))
}

@Test func threadSpawnOptionsWireAcceptsBoundaryQoSFlagsAndEmptyNamePairs() {
  for qos: UInt32 in [0, 5] {
    for flags: UInt32 in [0, ThreadSpawnOptionsContract.detachedFlag] {
      let wire = spawnOptionsWire(qos: qos, flags: flags, nameAddress: 0xffff, nameCount: 0)
      guard case .valid(let request) = parseSpawnOptions(wire) else {
        Issue.record("boundary thread-spawn options were refused")
        continue
      }
      #expect(request.qos == qos && request.flags == flags)
    }
  }
}

@Test func threadSpawnOptionsWireRefusesWrongCopiedNameEvidence() {
  let malformed: [UInt8] = [0xc0, 0x80]
  let wire = spawnOptionsWire(nameAddress: 0x1000, nameCount: UInt64(malformed.count))
  #expect(
    assessSpawnOptions(wire, copiedName: malformed)
      == .refused(.normalization(.malformedNameUTF8)))
  #expect(
    assessSpawnOptions(wire, copiedName: [0xc0])
      == .refused(.normalization(.copiedNameCountMismatch(expected: 2, copied: 1))))

  let defaulted = spawnOptionsWire(stackSize: 0)
  #expect(
    assessSpawnOptions(defaulted, defaultStackSize: 0)
      == .refused(.normalization(.absentDefaultStack)))
}

@Test func threadSpawnOptionsWireRefusesMalformedTruncatedAndTooLongNames() {
  let truncated: [UInt8] = [0xe2, 0x82]
  let truncatedWire = spawnOptionsWire(nameAddress: 0x1000, nameCount: UInt64(truncated.count))
  #expect(
    assessSpawnOptions(truncatedWire, copiedName: truncated)
      == .refused(.normalization(.malformedNameUTF8)))

  let maximumName = [UInt8](repeating: 0x61, count: 64)
  let maximumWire = spawnOptionsWire(nameAddress: 0x1000, nameCount: 64)
  guard case .valid(let maximum) = assessSpawnOptions(maximumWire, copiedName: maximumName) else {
    Issue.record("a maximum-length diagnostic name was refused")
    return
  }
  #expect(maximum.name.byteCount == 64)

  let longWire = spawnOptionsWire(nameAddress: 0x1000, nameCount: 65)
  #expect(parseSpawnOptions(longWire) == .refused(.nameTooLong(65)))
}

@Test func threadSpawnOptionsWireWriteRefusesAnInexactOutputShapeBeforeByteOne() {
  guard let request = ThreadSpawnOptionsWireRequest(
    stackSize: 1, guardSize: 1, qos: 0, flags: 0, nameAddress: 0, nameCount: 0)
  else {
    Issue.record("valid wire request construction was refused")
    return
  }
  for count in [ThreadSpawnOptionsWire.byteCount - 1, ThreadSpawnOptionsWire.byteCount + 1] {
    var output = [UInt8](repeating: 0xaa, count: count)
    let written = output.withUnsafeMutableBytes { bytes in
      ThreadSpawnOptionsWire.write(request, into: bytes)
    }
    #expect(!written)
    #expect(output.allSatisfy { $0 == 0xaa })
  }
}

@Test func threadSpawnOptionsWireDecodeAndNormalizeStayBoundedAtMaximumNameShape() {
  let name = [UInt8](repeating: 0x61, count: 64)
  let wire = spawnOptionsWire(
    stackSize: 0,
    guardSize: 0,
    qos: 5,
    flags: ThreadSpawnOptionsContract.detachedFlag,
    nameAddress: 0x1000,
    nameCount: 64)
  var valid = 0
  var qosSum: UInt64 = 0
  for _ in 0..<20_000 {
    if case .valid(let options) = assessSpawnOptions(wire, copiedName: name, isa: .rv64) {
      valid += 1
      qosSum &+= UInt64(options.qos)
    }
  }
  #expect(valid == 20_000)
  #expect(qosSum == 100_000)
}
