import TarwinSyscallEdge
import XCTest

private func put32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8)) }
}

private func put64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
}

private func launchRecord(_ mutate: (inout [UInt8]) -> Void = { _ in }) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 64)
  put64(0x2000, into: &bytes, at: 0)
  put64(4, into: &bytes, at: 8)
  put64(0x2100, into: &bytes, at: 24)
  mutate(&bytes)
  return bytes
}

private func decodedLaunch(_ bytes: [UInt8]) -> LaunchOptionsFacts? {
  bytes.withUnsafeBytes { LaunchOptionsFacts(wire: $0) }
}

final class LaunchJobEdgeTests: XCTestCase {
  func testLaunchOptionsWireUsesExactOffsets() {
    var bytes = launchRecord {
      put64(0x1111, into: &$0, at: 16)
      put32(2, into: &$0, at: 32)
      put32(5, into: &$0, at: 36)
      put64(0x2222, into: &$0, at: 40)
      put64(0x3333, into: &$0, at: 48)
    }
    put32(1, into: &bytes, at: 32)
    let facts = decodedLaunch(bytes)
    XCTAssertEqual(facts?.nameAddress, 0x2000)
    XCTAssertEqual(facts?.nameByteCount, 4)
    XCTAssertEqual(facts?.arguments, 0x1111)
    XCTAssertEqual(facts?.initialHandlesAddress, 0x2100)
    XCTAssertEqual(facts?.initialCount, 1)
    XCTAssertEqual(facts?.flags, 5)
    XCTAssertEqual(facts?.job, 0x2222)
    XCTAssertEqual(facts?.stackSize, 0x3333)
    XCTAssertEqual(facts?.reserved, 0)
    XCTAssertNil(decodedLaunch([UInt8](repeating: 0, count: 63)))
  }

  func testLaunchOptionsAcceptsZeroLengthSpansAtArbitraryAddresses() {
    let facts = LaunchOptionsFacts(
      nameAddress: UInt64.max, nameByteCount: 0,
      initialHandlesAddress: UInt64.max, initialCount: 0)
    XCTAssertEqual(assessLaunchOptions(facts, userRange: 0x1000..<0x2000), .valid)
  }

  func testLaunchOptionsRefusesWireEdgesBeforeCopyingVariableInput() {
    let user: Range<UInt64> = 0x1000..<0x3000
    XCTAssertEqual(
      assessLaunchOptions(
        LaunchOptionsFacts(nameAddress: 0x1000, nameByteCount: 65), userRange: user),
      .refused(.nameTooLong))
    XCTAssertEqual(
      assessLaunchOptions(
        LaunchOptionsFacts(nameAddress: 0x2fff, nameByteCount: 2), userRange: user),
      .refused(.invalidNameSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessLaunchOptions(
        LaunchOptionsFacts(initialCount: 257), userRange: user),
      .refused(.tooManyInitialEntries))
    XCTAssertEqual(
      assessLaunchOptions(
        LaunchOptionsFacts(initialHandlesAddress: 0x2ff1, initialCount: 1), userRange: user),
      .refused(.invalidInitialEntrySpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessLaunchOptions(LaunchOptionsFacts(flags: 8), userRange: user),
      .refused(.unknownFlags(8)))
    XCTAssertEqual(
      assessLaunchOptions(LaunchOptionsFacts(reserved: 1), userRange: user),
      .refused(.nonzeroReserved))
  }

  func testParentStartupTagBoundariesAreExact() {
    for tag: UInt32 in [0, 1, 8, 12, 15, 4095] {
      XCTAssertFalse(parentMaySupplyStartupTag(tag), "tag \(tag) must not be parent-suppliable")
    }
    for tag: UInt32 in [9, 10, 11, 4096, UInt32.max] {
      XCTAssertTrue(parentMaySupplyStartupTag(tag), "tag \(tag) must be parent-suppliable")
    }
  }

  func testStartupEntryWireFindsTheFirstReservedTagAndRejectsPartialEntries() {
    var bytes = [UInt8](repeating: 0, count: 48)
    put32(9, into: &bytes, at: 0)
    put32(4096, into: &bytes, at: 16)
    put32(12, into: &bytes, at: 32)
    let assessment = bytes.withUnsafeBytes { assessParentStartupEntryWire($0) }
    XCTAssertEqual(assessment, .refused(.reservedTag(index: 2, tag: 12)))
    let partial = Array(bytes[..<47]).withUnsafeBytes { assessParentStartupEntryWire($0) }
    XCTAssertEqual(partial, .refused(.byteCountNotWholeEntries))
  }

  func testProcessLaunchWireCopyOrderingAndValidation() {
    let user: Range<UInt64> = 0x1000..<0x3000
    func assess(
      _ options: [UInt8], entries: [UInt8], name: [UInt8], optionsAddress: UInt64 = 0x1000
    ) -> ProcessLaunchWireAssessment {
      options.withUnsafeBytes { optionsRaw in
        entries.withUnsafeBytes { entriesRaw in
          name.withUnsafeBytes { nameRaw in
            assessProcessLaunchWire(
              optionsAddress: optionsAddress, optionsCopied: optionsRaw,
              entriesCopied: entriesRaw, nameCopied: nameRaw, userRange: user)
          }
        }
      }
    }

    let valid = assess(launchRecord(), entries: [], name: Array("proc".utf8))
    guard case .valid(let facts) = valid else {
      return XCTFail("valid launch wire refused: \(valid)")
    }
    XCTAssertEqual(facts.nameAddress, 0x2000)
    XCTAssertEqual(facts.nameByteCount, 4)
    XCTAssertEqual(facts.initialCount, 0)

    XCTAssertEqual(
      assess(launchRecord(), entries: [], name: [], optionsAddress: 0x2fc1),
      .refused(.invalidOptionsSpan(.extendsBeyondUserEnd)))
    let missingOptions = [UInt8]().withUnsafeBytes { empty in
      assessProcessLaunchWire(
        optionsAddress: 0x1000, optionsCopied: nil,
        entriesCopied: empty, nameCopied: empty, userRange: user)
    }
    XCTAssertEqual(missingOptions, .refused(.optionsCopyFailed))
    XCTAssertEqual(
      assess(launchRecord { put64(65, into: &$0, at: 8) }, entries: [], name: []),
      .refused(.options(.nameTooLong)))

    var entry = [UInt8](repeating: 0, count: 16)
    put32(9, into: &entry, at: 0)
    let oneEntryOptions = launchRecord { put32(1, into: &$0, at: 32) }
    XCTAssertEqual(
      assess(oneEntryOptions, entries: entry, name: Array("proc".utf8)),
      .valid(LaunchOptionsFacts(
        nameAddress: 0x2000, nameByteCount: 4,
        initialHandlesAddress: 0x2100, initialCount: 1)))
    let missingEntries = oneEntryOptions.withUnsafeBytes { optionsRaw in
      Array("proc".utf8).withUnsafeBytes { nameRaw in
        assessProcessLaunchWire(
          optionsAddress: 0x1000, optionsCopied: optionsRaw,
          entriesCopied: nil, nameCopied: nameRaw, userRange: user)
      }
    }
    XCTAssertEqual(missingEntries, .refused(.entriesCopyFailed))
    put32(12, into: &entry, at: 0)
    XCTAssertEqual(
      assess(oneEntryOptions, entries: entry, name: [0xff, 0xff, 0xff, 0xff]),
      .refused(.invalidEntries(.reservedTag(index: 0, tag: 12))))

    put32(9, into: &entry, at: 0)
    let missingName = oneEntryOptions.withUnsafeBytes { optionsRaw in
      entry.withUnsafeBytes { entriesRaw in
        assessProcessLaunchWire(
          optionsAddress: 0x1000, optionsCopied: optionsRaw,
          entriesCopied: entriesRaw, nameCopied: nil, userRange: user)
      }
    }
    XCTAssertEqual(missingName, .refused(.nameCopyFailed))
    XCTAssertEqual(
      assess(oneEntryOptions, entries: entry, name: [0xff, 0xff, 0xff, 0xff]),
      .refused(.malformedUTF8Name))
    XCTAssertEqual(
      assess(launchRecord { put64(0, into: &$0, at: 8) }, entries: [], name: []),
      .valid(LaunchOptionsFacts(
        nameAddress: 0x2000, nameByteCount: 0,
        initialHandlesAddress: 0x2100, initialCount: 0)))
  }

  func testStartupRightsZeroPassesAndNonzeroOnlyNarrows() {
    XCTAssertEqual(interpretStartupRights(0), .passAsIs)
    XCTAssertEqual(interpretStartupRights(0x11), .narrowTo(0x11))
    let caller: UInt64 = 0b10101
    XCTAssertEqual(startupEntryRights(callerRights: caller, requestedRights: 0), caller)
    XCTAssertEqual(startupEntryRights(callerRights: caller, requestedRights: 0b10001), 0b10001)
    XCTAssertEqual(startupEntryRights(callerRights: caller, requestedRights: 0b11110), 0b10100)
  }

  func testJobPolicyWireUsesExactOffsetsAndReservedShape() {
    var bytes = [UInt8](repeating: 0, count: 64)
    put32(7, into: &bytes, at: 0)
    put32(8, into: &bytes, at: 4)
    put32(9, into: &bytes, at: 8)
    put64(12345, into: &bytes, at: 16)
    put32(3, into: &bytes, at: 24)
    put32(4, into: &bytes, at: 28)
    put32(7, into: &bytes, at: 32)
    let facts = bytes.withUnsafeBytes { JobPolicyFacts(wire: $0) }
    XCTAssertEqual(facts?.maxProcesses, 7)
    XCTAssertEqual(facts?.maxThreads, 8)
    XCTAssertEqual(facts?.maxHandlesPerProcess, 9)
    XCTAssertEqual(facts?.memoryLimit, 12345)
    XCTAssertEqual(facts?.cpuShare, 3)
    XCTAssertEqual(facts?.maxQos, 4)
    XCTAssertEqual(facts?.flags, 7)
    XCTAssertNil([UInt8](repeating: 0, count: 63).withUnsafeBytes { JobPolicyFacts(wire: $0) })
  }

  func testJobPolicyRejectsReservedUnknownAndUnrepresentableValues() {
    var reserved = JobPolicyFacts()
    reserved.reserved0 = 1
    XCTAssertEqual(assessJobPolicy(reserved), .refused(.nonzeroReserved(offset: 12)))
    XCTAssertEqual(
      assessJobPolicy(JobPolicyFacts(flags: 8)), .refused(.unknownFlags(8)))
    XCTAssertEqual(
      assessJobPolicy(JobPolicyFacts(maxProcesses: 1_048_577)),
      .refused(.processesAboveArchitecturalMaximum))
    XCTAssertEqual(
      assessJobPolicy(JobPolicyFacts(maxThreads: 65_537)),
      .refused(.threadsAboveArchitecturalMaximum))
    XCTAssertEqual(
      assessJobPolicy(JobPolicyFacts(maxHandlesPerProcess: 1_048_577)),
      .refused(.handlesAboveArchitecturalMaximum))
    XCTAssertEqual(
      assessJobPolicy(JobPolicyFacts(maxQos: 6)), .refused(.unknownQos(6)))
    XCTAssertEqual(
      assessJobPolicy(
        JobPolicyFacts(
          maxProcesses: 1_048_576, maxThreads: 65_536,
          maxHandlesPerProcess: 1_048_576, maxQos: 5, flags: 7)),
      .valid)
  }

  func testJobPolicyTighteningTreatsInheritingZerosAsUnstatedOnlyWhereDefined() {
    let ceiling = JobPolicyCeilingFacts(
      maxProcesses: 20, maxThreads: 100, maxHandlesPerProcess: 200,
      memoryLimit: 1000, cpuShare: 50, maxQos: 4)
    XCTAssertTrue(
      jobPolicyTightens(
        JobPolicyFacts(
          maxProcesses: 20, maxThreads: 100, maxHandlesPerProcess: 200,
          memoryLimit: 0, cpuShare: 0, maxQos: 4),
        ceiling: ceiling))
    XCTAssertFalse(
      jobPolicyTightens(JobPolicyFacts(maxProcesses: 21), ceiling: ceiling))
    XCTAssertFalse(
      jobPolicyTightens(JobPolicyFacts(memoryLimit: 1001), ceiling: ceiling))
    XCTAssertFalse(
      jobPolicyTightens(JobPolicyFacts(cpuShare: 51), ceiling: ceiling))
    XCTAssertFalse(
      jobPolicyTightens(JobPolicyFacts(maxQos: 5), ceiling: ceiling))
    XCTAssertTrue(jobPolicyTightens(JobPolicyFacts(maxThreads: 0, maxHandlesPerProcess: 0), ceiling: ceiling))
  }

  func testJobWidthResolutionSeparatesCreationDefaultFromSetPolicyRetention() {
    XCTAssertEqual(
      resolveJobPolicyWidth(requested: 0, ceiling: 80, systemDefault: 100, creating: true), 80)
    XCTAssertEqual(
      resolveJobPolicyWidth(requested: 0, ceiling: 120, systemDefault: 100, creating: true), 100)
    XCTAssertEqual(
      resolveJobPolicyWidth(requested: 0, ceiling: 80, systemDefault: 100, creating: false), 80)
    XCTAssertEqual(
      resolveJobPolicyWidth(requested: 42, ceiling: 80, systemDefault: 100, creating: true), 42)
  }
}
