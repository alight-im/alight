import TarwinSyscallEdge
import XCTest

private func putWire64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<8 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

private func putWire32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<4 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
  }
}

private func controlBlockBytes(
  selfAddress: UInt64, reserved48: UInt64 = 0, reserved56: UInt64 = 0
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 64)
  putWire64(selfAddress, into: &bytes, at: 0)
  putWire64(0x1111, into: &bytes, at: 8)
  putWire64(0x4000_0000, into: &bytes, at: 16)
  putWire64(0x2222, into: &bytes, at: 24)
  putWire64(0x3333, into: &bytes, at: 32)
  putWire64(0x4444, into: &bytes, at: 40)
  putWire64(reserved48, into: &bytes, at: 48)
  putWire64(reserved56, into: &bytes, at: 56)
  return bytes
}

private func processCreateOptionBytes(
  executable: UInt64 = 0x101, bootstrap: UInt64 = 0x202, stackSize: UInt64 = 0x606,
  signingSource: UInt32 = 1, flags: UInt32 = 3, reserved: UInt64 = 0
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 64)
  putWire64(executable, into: &bytes, at: 0)
  putWire64(bootstrap, into: &bytes, at: 8)
  putWire64(0x303, into: &bytes, at: 16)
  putWire64(0x404, into: &bytes, at: 24)
  putWire64(0x505, into: &bytes, at: 32)
  putWire64(stackSize, into: &bytes, at: 40)
  putWire32(signingSource, into: &bytes, at: 48)
  putWire32(flags, into: &bytes, at: 52)
  putWire64(reserved, into: &bytes, at: 56)
  return bytes
}

private func jobPolicyBytes(maxQos: UInt32 = 5) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 64)
  putWire32(8, into: &bytes, at: 0)
  putWire32(64, into: &bytes, at: 4)
  putWire32(128, into: &bytes, at: 8)
  putWire64(1_000_000, into: &bytes, at: 16)
  putWire32(20, into: &bytes, at: 24)
  putWire32(maxQos, into: &bytes, at: 28)
  putWire32(7, into: &bytes, at: 32)
  return bytes
}

final class ProcessJobCreationWireEdgeTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1000..<0x100_0000
  private let stackBase: UInt64 = 0x40_0000
  private let stackSize: UInt64 = 128 * 1024 + 1
  private let controlBlock: UInt64 = 0x50_0000

  private func assessValidThreadCreate(
    controlBytes: [UInt8]? = nil, stackBase: UInt64? = nil,
    stackSize: UInt64? = nil, controlBlock: UInt64? = nil,
    userRange: Range<UInt64>? = nil
  ) -> ThreadCreateWireAssessment {
    let tcb = controlBlock ?? self.controlBlock
    let bytes = controlBytes ?? controlBlockBytes(selfAddress: tcb)
    return bytes.withUnsafeBytes {
      assessThreadCreateWire(
        entry: 0x3000, argument: 0xabcd, stackBase: stackBase ?? self.stackBase,
        stackSize: stackSize ?? self.stackSize, threadControlBlock: tcb,
        controlBlockCopied: $0, userRange: userRange ?? self.userRange)
    }
  }

  func testThreadCreateAcceptsExactGeometryAndComputesShadowPayload() {
    XCTAssertEqual(
      assessValidThreadCreate(), .valid(shadowPayloadBytes: 16 * 1024 + 1))
    XCTAssertEqual(
      assessValidThreadCreate(stackSize: 1), .valid(shadowPayloadBytes: 16 * 1024))
    XCTAssertEqual(
      assessValidThreadCreate(stackSize: 128 * 1024),
      .valid(shadowPayloadBytes: 16 * 1024))
  }

  func testThreadCreateRejectsZeroScalarsAndStackOverflowBeforeMemoryEvidence() {
    let tcbBytes = controlBlockBytes(selfAddress: controlBlock)
    let assessments: [ThreadCreateWireAssessment] = tcbBytes.withUnsafeBytes { copied in
      [
        assessThreadCreateWire(
          entry: 0, argument: 0, stackBase: stackBase, stackSize: stackSize,
          threadControlBlock: controlBlock, controlBlockCopied: copied, userRange: userRange),
        assessThreadCreateWire(
          entry: 0x3000, argument: 0, stackBase: 0, stackSize: stackSize,
          threadControlBlock: controlBlock, controlBlockCopied: copied, userRange: userRange),
        assessThreadCreateWire(
          entry: 0x3000, argument: 0, stackBase: stackBase, stackSize: 0,
          threadControlBlock: controlBlock, controlBlockCopied: copied, userRange: userRange),
        assessThreadCreateWire(
          entry: 0x3000, argument: 0, stackBase: stackBase, stackSize: stackSize,
          threadControlBlock: 0, controlBlockCopied: copied, userRange: userRange),
        assessThreadCreateWire(
          entry: 0x3000, argument: 0, stackBase: UInt64.max - 10, stackSize: 32,
          threadControlBlock: controlBlock, controlBlockCopied: copied, userRange: userRange),
      ]
    }
    XCTAssertEqual(
      assessments,
      [
        .refused(.zeroEntry), .refused(.zeroStackBase), .refused(.zeroStackSize),
        .refused(.zeroThreadControlBlock), .refused(.stackRangeOverflow),
      ])
  }

  func testThreadCreateRequiresWholeStackMinimumGuardAndControlBlockSpans() {
    XCTAssertEqual(
      assessValidThreadCreate(stackBase: 0x8000, stackSize: 0x1000),
      .refused(.guardBelowMinimum))
    XCTAssertEqual(
      assessValidThreadCreate(stackBase: 0xff_f000, stackSize: 0x2000),
      .refused(.invalidStackSpan(.extendsBeyondUserEnd)))

    let guardCrossingRange: Range<UInt64> = 0x8000..<0x100_0000
    XCTAssertEqual(
      assessValidThreadCreate(
        stackBase: 0x1_1000, stackSize: 0x1000, userRange: guardCrossingRange),
      .refused(.invalidGuardSpan(.belowUserRange)))

    var misaligned = controlBlockBytes(selfAddress: 0x50_0001)
    misaligned[0] = 1
    XCTAssertEqual(
      assessValidThreadCreate(controlBytes: misaligned, controlBlock: 0x50_0001),
      .refused(.invalidControlBlockSpan(.misaligned)))
    XCTAssertEqual(
      assessValidThreadCreate(controlBlock: 0xff_ffff),
      .refused(.invalidControlBlockSpan(.misaligned)))
  }

  func testThreadCreateControlBlockOverlapEdgesAndAdjacencyAreExact() {
    let evenStackSize: UInt64 = 128 * 1024
    let beforeGuard = stackBase - 64 * 1024 - 64
    let afterStack = stackBase + evenStackSize
    XCTAssertEqual(
      assessValidThreadCreate(
        controlBytes: controlBlockBytes(selfAddress: beforeGuard),
        stackSize: evenStackSize, controlBlock: beforeGuard),
      .valid(shadowPayloadBytes: 16 * 1024))
    XCTAssertEqual(
      assessValidThreadCreate(
        controlBytes: controlBlockBytes(selfAddress: afterStack),
        stackSize: evenStackSize, controlBlock: afterStack),
      .valid(shadowPayloadBytes: 16 * 1024))
    XCTAssertEqual(
      assessValidThreadCreate(
        controlBytes: controlBlockBytes(selfAddress: stackBase),
        stackSize: evenStackSize, controlBlock: stackBase),
      .refused(.controlBlockOverlapsStack))
    let insideGuard = stackBase - 64
    XCTAssertEqual(
      assessValidThreadCreate(
        controlBytes: controlBlockBytes(selfAddress: insideGuard),
        stackSize: evenStackSize, controlBlock: insideGuard),
      .refused(.controlBlockOverlapsGuard))
  }

  func testThreadCreateValidatesOneImmutableControlBlockSnapshot() {
    XCTAssertEqual(
      assessThreadCreateWire(
        entry: 0x3000, argument: 0, stackBase: stackBase, stackSize: stackSize,
        threadControlBlock: controlBlock, controlBlockCopied: nil, userRange: userRange),
      .refused(.controlBlockCopyFailed))
    let short = [UInt8](repeating: 0, count: 63)
    XCTAssertEqual(
      short.withUnsafeBytes {
        assessThreadCreateWire(
          entry: 0x3000, argument: 0, stackBase: stackBase, stackSize: stackSize,
          threadControlBlock: controlBlock, controlBlockCopied: $0, userRange: userRange)
      }, .refused(.controlBlockCopyFailed))

    XCTAssertEqual(
      assessValidThreadCreate(
        controlBytes: controlBlockBytes(selfAddress: controlBlock + 64)),
      .refused(
        .controlBlockContents(
          .selfPointerMismatch(expected: controlBlock, actual: controlBlock + 64))))
    XCTAssertEqual(
      assessValidThreadCreate(
        controlBytes: controlBlockBytes(selfAddress: controlBlock, reserved48: 1)),
      .refused(.controlBlockContents(.nonzeroReserved(offset: 48))))
    XCTAssertEqual(
      assessValidThreadCreate(
        controlBytes: controlBlockBytes(selfAddress: controlBlock, reserved56: 1)),
      .refused(.controlBlockContents(.nonzeroReserved(offset: 56))))
  }

  func testProcessCreateOptionsDecodeExactLittleEndianOffsets() {
    let bytes = processCreateOptionBytes()
    let assessment = bytes.withUnsafeBytes {
      assessProcessCreateWire(optionsAddress: 0x2001, optionsCopied: $0, userRange: userRange, defaultStackSize: 128 * 1024)
    }
    guard case .valid(let facts) = assessment else {
      XCTFail("valid Process.create options were refused: \(assessment)")
      return
    }
    XCTAssertEqual(facts.executable, 0x101)
    XCTAssertEqual(facts.bootstrap, 0x202)
    XCTAssertEqual(facts.appID, 0x303)
    XCTAssertEqual(facts.team, 0x404)
    XCTAssertEqual(facts.entitlements, 0x505)
    XCTAssertEqual(facts.stackSize, 0x606)
    XCTAssertEqual(facts.signingSource, 1)
    XCTAssertEqual(facts.flags, 3)
    XCTAssertTrue(facts.developerMode)
    XCTAssertTrue(facts.isMain)
    XCTAssertNil([UInt8](repeating: 0, count: 63).withUnsafeBytes {
      ProcessCreateOptionsFacts(wire: $0)
    })
  }

  func testProcessCreateOptionsSpanIsByteGranularAndExactlyBounded() {
    let bytes = processCreateOptionBytes()
    bytes.withUnsafeBytes { copied in
      guard
        case .valid = assessProcessCreateWire(
          optionsAddress: 0x2001, optionsCopied: copied, userRange: userRange, defaultStackSize: 128 * 1024),
        case .valid = assessProcessCreateWire(
          optionsAddress: userRange.upperBound - 64, optionsCopied: copied,
          userRange: userRange, defaultStackSize: 128 * 1024)
      else {
        XCTFail("byte-granular or exact-end Process.create spans were refused")
        return
      }
      XCTAssertEqual(
        assessProcessCreateWire(
          optionsAddress: userRange.upperBound - 63, optionsCopied: copied,
          userRange: userRange, defaultStackSize: 128 * 1024),
        .refused(.invalidOptionsSpan(.extendsBeyondUserEnd)))
      XCTAssertEqual(
        assessProcessCreateWire(
          optionsAddress: userRange.lowerBound - 1, optionsCopied: copied,
          userRange: userRange, defaultStackSize: 128 * 1024),
        .refused(.invalidOptionsSpan(.belowUserRange)))
    }
  }

  func testProcessCreateCopyFailureAndScalarVocabularyAreExact() {
    XCTAssertEqual(
      assessProcessCreateWire(optionsAddress: 0x2000, optionsCopied: nil, userRange: userRange, defaultStackSize: 128 * 1024),
      .refused(.optionsCopyFailed))
    let short = [UInt8](repeating: 0, count: 63)
    XCTAssertEqual(
      short.withUnsafeBytes {
        assessProcessCreateWire(optionsAddress: 0x2000, optionsCopied: $0, userRange: userRange, defaultStackSize: 128 * 1024)
      }, .refused(.optionsCopyFailed))

    let invalidCases: [([UInt8], ProcessCreateWireIssue)] = [
      (processCreateOptionBytes(executable: 0), .zeroExecutableHandle),
      (processCreateOptionBytes(bootstrap: 0), .zeroBootstrapHandle),
      (processCreateOptionBytes(signingSource: 4), .unknownSigningSource(4)),
      (processCreateOptionBytes(signingSource: 0x100), .unknownSigningSource(0x100)),
      (processCreateOptionBytes(flags: 4), .unknownFlags(4)),
      (processCreateOptionBytes(reserved: 1), .nonzeroReserved(1)),
      (processCreateOptionBytes(signingSource: 2, flags: 2), .developerSignatureWithoutDeveloperMode),
    ]
    for (bytes, issue) in invalidCases {
      XCTAssertEqual(
        bytes.withUnsafeBytes {
          assessProcessCreateWire(optionsAddress: 0x2000, optionsCopied: $0, userRange: userRange, defaultStackSize: 128 * 1024)
        }, .refused(issue))
    }

    let defaulting = processCreateOptionBytes(stackSize: 0)
    XCTAssertEqual(
      defaulting.withUnsafeBytes {
        assessProcessCreateWire(
          optionsAddress: 0x2000, optionsCopied: $0, userRange: userRange,
          defaultStackSize: 0)
      }, .refused(.absentDefaultStack))
    guard
      case .valid = defaulting.withUnsafeBytes({
        assessProcessCreateWire(
          optionsAddress: 0x2000, optionsCopied: $0, userRange: userRange,
          defaultStackSize: 128 * 1024)
      })
    else {
      XCTFail("a zero stack selector with nonzero default evidence was refused")
      return
    }
  }

  func testJobPolicyOperandRequiresAlignedWholeFixedRecordAndSnapshot() {
    let bytes = jobPolicyBytes()
    bytes.withUnsafeBytes { copied in
      XCTAssertEqual(
        assessJobPolicyOperandWire(
          policyAddress: 0x2008, policyCopied: copied, userRange: userRange),
        .valid(JobPolicyFacts(
          maxProcesses: 8, maxThreads: 64, maxHandlesPerProcess: 128,
          memoryLimit: 1_000_000, cpuShare: 20, maxQos: 5, flags: 7)))
      XCTAssertEqual(
        assessJobPolicyOperandWire(
          policyAddress: 0x2001, policyCopied: copied, userRange: userRange),
        .refused(.invalidPolicySpan(.misaligned)))
      XCTAssertEqual(
        assessJobPolicyOperandWire(
          policyAddress: userRange.upperBound - 63, policyCopied: copied,
          userRange: userRange),
        .refused(.invalidPolicySpan(.misaligned)))
    }
    XCTAssertEqual(
      assessJobPolicyOperandWire(policyAddress: 0x2008, policyCopied: nil, userRange: userRange),
      .refused(.policyCopyFailed))
  }

  func testJobPolicyOperandComposesCopiedScalarValidation() {
    let invalid = jobPolicyBytes(maxQos: 6)
    XCTAssertEqual(
      invalid.withUnsafeBytes {
        assessJobPolicyOperandWire(
          policyAddress: 0x2008, policyCopied: $0, userRange: userRange)
      }, .refused(.policy(.unknownQos(6))))

    var reserved = jobPolicyBytes()
    putWire32(1, into: &reserved, at: 12)
    XCTAssertEqual(
      reserved.withUnsafeBytes {
        assessJobPolicyOperandWire(
          policyAddress: 0x2008, policyCopied: $0, userRange: userRange)
      }, .refused(.policy(.nonzeroReserved(offset: 12))))
  }
}
