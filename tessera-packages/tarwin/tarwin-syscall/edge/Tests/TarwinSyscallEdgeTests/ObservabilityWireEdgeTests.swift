import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ObservabilityWireEdgeTests: XCTestCase {
  private let user: Range<UInt64> = 0x1000..<0x1_0000
  private let signatureBytes = UInt64(64 + 3_309)

  private func probeAssessment(
    hook: UInt64 = 1,
    point: UInt64 = 7,
    imageAddress: UInt64 = 0x1000,
    imageBytes: UInt64? = nil,
    imageCopied: Bool = true,
    mapAddress: UInt64 = 0x2000,
    mapCount: UInt64 = 0,
    mapWords: [UInt64]? = [],
    network: UInt64 = 0
  ) -> ProbeAttachWireAssessment {
    let bytes = imageBytes ?? (signatureBytes + 1)
    if let mapWords {
      return mapWords.withUnsafeBufferPointer {
        assessProbeAttachWire(
          hookWord: hook, point: point,
          imageAddress: imageAddress, imageByteCount: bytes, imageCopySucceeded: imageCopied,
          mapAddress: mapAddress, mapCount: mapCount, mapWords: $0,
          network: network, userRange: user)
      }
    }
    return assessProbeAttachWire(
      hookWord: hook, point: point,
      imageAddress: imageAddress, imageByteCount: bytes, imageCopySucceeded: imageCopied,
      mapAddress: mapAddress, mapCount: mapCount, mapWords: nil,
      network: network, userRange: user)
  }

  func testDebugAnswerResponseIsClosedVocabulary() {
    XCTAssertEqual(assessDebugAnswerExceptionWire(response: 0), .valid(.unhandled))
    XCTAssertEqual(assessDebugAnswerExceptionWire(response: 1), .valid(.resumeThread))
    XCTAssertEqual(assessDebugAnswerExceptionWire(response: 2), .valid(.terminateThread))
    XCTAssertEqual(assessDebugAnswerExceptionWire(response: 3), .refusedUnknownResponse(3))
    XCTAssertEqual(
      assessDebugAnswerExceptionWire(response: .max), .refusedUnknownResponse(.max))
  }

  func testProbeHookPointSignatureAndAuthorityShape() {
    XCTAssertEqual(
      probeAssessment(),
      .valid(
        ProbeAttachWireFacts(
          hook: .tracepoint, point: 7, imageByteCount: signatureBytes + 1,
          mapCount: 0, usesNetworkAuthority: false)))

    XCTAssertEqual(probeAssessment(hook: 0), .refused(.unknownHook(0)))
    XCTAssertEqual(probeAssessment(hook: 12), .refused(.unknownHook(12)))
    XCTAssertEqual(probeAssessment(hook: .max), .refused(.unknownHook(.max)))
    XCTAssertEqual(probeAssessment(point: 0), .refused(.zeroHookPoint))
    XCTAssertEqual(
      probeAssessment(imageBytes: signatureBytes),
      .refused(.imageNotLargerThanSignature(signatureBytes)))
    XCTAssertEqual(
      probeAssessment(imageBytes: 0),
      .refused(.imageNotLargerThanSignature(0)))

    XCTAssertEqual(
      probeAssessment(hook: 9, network: 0),
      .refused(.authorityShapeMismatch(hook: .packet, network: 0)))
    XCTAssertEqual(
      probeAssessment(hook: 10, network: 44),
      .valid(
        ProbeAttachWireFacts(
          hook: .endpoint, point: 7, imageByteCount: signatureBytes + 1,
          mapCount: 0, usesNetworkAuthority: true)))
    XCTAssertEqual(
      probeAssessment(hook: 1, network: 44),
      .refused(.authorityShapeMismatch(hook: .tracepoint, network: 44)))
  }

  func testProbeImageAndMapSpansAndCopyOutcomes() {
    XCTAssertEqual(
      probeAssessment(imageAddress: 0x0fff),
      .refused(.invalidImageSpan(.belowUserRange)))
    XCTAssertEqual(
      probeAssessment(imageAddress: 0xfff0),
      .refused(.invalidImageSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      probeAssessment(imageCopied: false), .refused(.imageCopyFailed))

    XCTAssertEqual(
      probeAssessment(mapCount: 65, mapWords: nil),
      .refused(.tooManyMaps(65)))
    XCTAssertEqual(
      probeAssessment(mapAddress: 0x0ff8, mapCount: 1, mapWords: [9]),
      .refused(.invalidMapSpan(.belowUserRange)))
    XCTAssertEqual(
      probeAssessment(mapAddress: 0xfff8, mapCount: 2, mapWords: [9, 10]),
      .refused(.invalidMapSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      probeAssessment(mapCount: 1, mapWords: nil), .refused(.mapCopyFailed))
    XCTAssertEqual(
      probeAssessment(mapCount: 2, mapWords: [9]),
      .refused(.mapCopyFailed))

    // A zero count performs no copy and is valid at an arbitrary address.
    XCTAssertEqual(
      probeAssessment(mapAddress: 0, mapCount: 0, mapWords: nil),
      .valid(
        ProbeAttachWireFacts(
          hook: .tracepoint, point: 7, imageByteCount: signatureBytes + 1,
          mapCount: 0, usesNetworkAuthority: false)))
  }

  func testProbeDuplicateMapSnapshotIsMalformedBeforeHandleEvidence() {
    XCTAssertEqual(
      probeAssessment(mapCount: 2, mapWords: [9, 10]),
      .valid(
        ProbeAttachWireFacts(
          hook: .tracepoint, point: 7, imageByteCount: signatureBytes + 1,
          mapCount: 2, usesNetworkAuthority: false)))
    XCTAssertEqual(
      probeAssessment(mapCount: 3, mapWords: [9, 10, 9]),
      .refused(.duplicateMap(9)))

    // Zero handle names are handle-resolution evidence when they occur once;
    // repetition is already a duplicate-map wire fact.
    XCTAssertEqual(
      probeAssessment(mapCount: 2, mapWords: [0, 0]),
      .refused(.duplicateMap(0)))
  }

  func testPerformanceCreateScopeMaskAndSamplingBit() {
    XCTAssertEqual(
      assessPerformanceSessionCreateWire(scopeWord: 1),
      .valid(PerformanceSessionCreateWireFacts(scope: 1, sampleRing: false)))
    XCTAssertEqual(
      assessPerformanceSessionCreateWire(scopeWord: 2),
      .valid(PerformanceSessionCreateWireFacts(scope: 2, sampleRing: false)))
    XCTAssertEqual(
      assessPerformanceSessionCreateWire(scopeWord: 3 | (1 << 8)),
      .valid(PerformanceSessionCreateWireFacts(scope: 3, sampleRing: true)))
    XCTAssertEqual(
      assessPerformanceSessionCreateWire(scopeWord: 0),
      .refused(.unknownScope(0)))
    XCTAssertEqual(
      assessPerformanceSessionCreateWire(scopeWord: 4),
      .refused(.unknownScopeBits(4)))
    XCTAssertEqual(
      assessPerformanceSessionCreateWire(scopeWord: 1 | (1 << 9)),
      .refused(.unknownScopeBits(1 << 9)))
  }

  func testPerformanceCounterSelectionVocabularyPrivilegesAndRaw() {
    XCTAssertEqual(
      assessPerformanceSessionStartWire(word: 2 | (1 << 8), raw: 0, period: 0),
      .valid(
        CounterSelectionWireFacts(
          event: .instructions, raw: 0, user: true, kernel: false, period: 0)))
    XCTAssertEqual(
      assessPerformanceSessionStartWire(
        word: 255 | (1 << 8) | (1 << 9), raw: 0x1234, period: 4_096),
      .valid(
        CounterSelectionWireFacts(
          event: .raw, raw: 0x1234, user: true, kernel: true, period: 4_096)))

    XCTAssertEqual(
      assessPerformanceSessionStartWire(word: 1 << 10, raw: 0, period: 0),
      .refused(.reservedWordBits(1)))
    XCTAssertEqual(
      assessPerformanceSessionStartWire(word: 7 | (1 << 8), raw: 0, period: 0),
      .refused(.unknownEvent(7)))
    XCTAssertEqual(
      assessPerformanceSessionStartWire(word: 0 | (1 << 8), raw: 0, period: 0),
      .refused(.unknownEvent(0)))
    XCTAssertEqual(
      assessPerformanceSessionStartWire(word: 1, raw: 0, period: 0),
      .refused(.noPrivilegeSelected))
    XCTAssertEqual(
      assessPerformanceSessionStartWire(word: 1 | (1 << 8), raw: 1, period: 0),
      .refused(.nonzeroRawForArchitectedEvent(1)))
  }

  func testPerformanceCounterSelectionPeriodClosedInterval() {
    XCTAssertEqual(
      assessPerformanceSessionStartWire(word: 1 | (1 << 8), raw: 0, period: 0),
      .valid(
        CounterSelectionWireFacts(
          event: .cycles, raw: 0, user: true, kernel: false, period: 0)))
    XCTAssertEqual(
      assessPerformanceSessionStartWire(word: 1 | (1 << 8), raw: 0, period: 4_095),
      .refused(.samplingPeriodTooShort(4_095)))
    XCTAssertEqual(
      assessPerformanceSessionStartWire(word: 1 | (1 << 8), raw: 0, period: 1 << 31),
      .valid(
        CounterSelectionWireFacts(
          event: .cycles, raw: 0, user: true, kernel: false, period: 1 << 31)))
    XCTAssertEqual(
      assessPerformanceSessionStartWire(
        word: 1 | (1 << 8), raw: 0, period: (UInt64(1) << 31) + 1),
      .refused(.samplingPeriodTooLong((UInt64(1) << 31) + 1)))
  }
}
