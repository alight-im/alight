import TarwinIPC
import XCTest

final class PortSubmissionTests: XCTestCase {
  private func frame(
    _ opcode: UInt32, object: UInt64 = 9, deadline: UInt64 = 0,
    _ a0: UInt64 = 0, _ a1: UInt64 = 0, _ a2: UInt64 = 0, _ a3: UInt64 = 0
  ) -> PortSubmissionFrame {
    PortSubmissionFrame(
      key: 0x1122_3344_5566_7788, opcode: opcode, object: object, deadline: deadline,
      argument0: a0, argument1: a1, argument2: a2, argument3: a3)
  }

  func testFrameRoundTripAndExactWireLayout() {
    let frame = self.frame(77, object: 0x0102_0304_0506_0708, deadline: 99, 1, 2, 3, 4)
    let record = frame.record()
    XCTAssertEqual(record.words[0], 0x5566_7788)
    XCTAssertEqual(record.words[1], 0x1122_3344)
    XCTAssertEqual(record.words[2], 77)
    XCTAssertEqual(record.words[3], 0)
    XCTAssertEqual(record.words[4], 0x0506_0708)
    XCTAssertEqual(record.words[5], 0x0102_0304)
    XCTAssertEqual(record.words[6], 99)
    XCTAssertEqual(record.words[7], 0)
    XCTAssertEqual(record.words[8], 1)
    XCTAssertEqual(record.words[10], 2)
    XCTAssertEqual(record.words[12], 3)
    XCTAssertEqual(record.words[14], 4)
    for i in 16..<32 { XCTAssertEqual(record.words[i], 0) }
    guard let parsed = PortSubmissionFrame(record: record) else { return XCTFail("parse failed") }
    XCTAssertEqual(parsed.key, frame.key)
    XCTAssertEqual(parsed.opcode, 77)
    XCTAssertEqual(parsed.object, frame.object)
    XCTAssertEqual(parsed.deadline, 99)
    XCTAssertEqual(parsed.argument0, 1)
    XCTAssertEqual(parsed.argument1, 2)
    XCTAssertEqual(parsed.argument2, 3)
    XCTAssertEqual(parsed.argument3, 4)
  }

  func testOpcodeNamespaceBitsNeverEnterTheCoreOperationSpace() {
    XCTAssertEqual(PortSubmissionOpcode.namespace(0x0700_0002), 7)
    XCTAssertEqual(PortSubmissionOpcode.operation(0x0700_0002), 2)
    XCTAssertNil(PortSubmission(record: frame(0x0100_0002, object: 4, deadline: 0, 100).record()))
  }

  func testFrameRejectsReservedAndOutOfRecordWords() {
    var record = frame(1).record()
    record.words[3] = 1
    XCTAssertNil(PortSubmissionFrame(record: record))
    record = frame(1).record()
    record.words[16] = 1
    XCTAssertNil(PortSubmissionFrame(record: record))
    record = RingRecord()
    // Opcode zero is structurally valid framing for an unknown operation;
    // the dispatcher, not the frame parser, classifies it as Unsupported.
    XCTAssertNotNil(PortSubmissionFrame(record: record))
    XCTAssertNil(PortSubmission(record: record))
  }

  func testSignalWaitValidation() {
    guard let once = PortSubmission(record: frame(1, object: 4, deadline: 0, 5, 0).record()),
      case .signalWait(let wait) = once.payload
    else { return XCTFail("wait did not parse") }
    XCTAssertEqual(wait.mask, 5)
    XCTAssertEqual(wait.options.rawValue, 0)

    for badArgument1: UInt64 in [3, .max] {
      XCTAssertNil(PortSubmission(record: frame(1, object: 4, deadline: 0, 5, badArgument1).record()))
    }
    XCTAssertNil(PortSubmission(record: frame(1, object: 4, deadline: 0, 0, 0).record()))
    XCTAssertNil(PortSubmission(record: frame(1, object: 0, deadline: 0, 5, 0).record()))
    XCTAssertNil(PortSubmission(record: frame(1, object: 4, deadline: 1, 5, 0).record()))
    XCTAssertNil(PortSubmission(record: frame(1, object: 4, deadline: 0, 5, 0, 1).record()))
  }

  func testTimerValidation() {
    guard let oneShot = PortSubmission(record: frame(2, object: 4, deadline: 0, 100, 7, 0, 1).record()),
      case .timer(let timer, periodic: false) = oneShot.payload
    else {
      return XCTFail("one-shot did not parse")
    }
    XCTAssertEqual(timer.first, 100)
    XCTAssertEqual(timer.period, 0)
    XCTAssertEqual(timer.slack, 7)
    XCTAssertTrue(timer.wake)

    guard let repeating = PortSubmission(record: frame(3, object: 4, deadline: 0, 100, 7, 50, 0).record()),
      case .timer(let periodicTimer, periodic: true) = repeating.payload
    else {
      return XCTFail("periodic did not parse")
    }
    XCTAssertEqual(periodicTimer.first, 100)
    XCTAssertEqual(periodicTimer.slack, 7)
    XCTAssertEqual(periodicTimer.period, 50)
    XCTAssertFalse(periodicTimer.wake)

    XCTAssertNil(PortSubmission(record: frame(3, object: 4, deadline: 0, 100, 7, 0, 0).record()))
    XCTAssertNil(PortSubmission(record: frame(2, object: 4, deadline: 0, 100, 7, 2, 0).record()))
    XCTAssertNil(PortSubmission(record: frame(2, object: 4, deadline: 0, 100, 7, 0, 2).record()))
    XCTAssertNil(PortSubmission(record: frame(2, object: 4, deadline: 1, 100, 7, 0, 0).record()))
  }

  func testChannelMessageValidationAndLimits() {
    guard let write = PortSubmission(record: frame(4, object: 8, deadline: 0, 1000, 65536, 2000, 64).record()),
      case .channelWrite(let message) = write.payload
    else { return XCTFail("write did not parse") }
    XCTAssertEqual(message.bytesAddress, 1000)
    XCTAssertEqual(message.byteCount, 65536)
    XCTAssertEqual(message.handlesAddress, 2000)
    XCTAssertEqual(message.handleCount, 64)

    guard let read = PortSubmission(record: frame(5, object: 8, deadline: 0, 0, 0, 0, 0).record()),
      case .channelRead(let empty) = read.payload
    else { return XCTFail("read did not parse") }
    XCTAssertEqual(empty.byteCount, 0)
    XCTAssertEqual(empty.handleCount, 0)

    // Read dimensions are output capacities, not message sizes. Byte capacity
    // is a full buffer width, while the public handle capacity is UInt32.
    guard let largeRead = PortSubmission(
      record: frame(5, object: 8, deadline: 0, 0, .max, 0, UInt64(UInt32.max)).record()),
      case .channelRead(let large) = largeRead.payload
    else { return XCTFail("large-capacity read did not parse") }
    XCTAssertEqual(large.byteCount, .max)
    XCTAssertEqual(large.handleCount, UInt64(UInt32.max))
    XCTAssertNil(PortSubmission(record: frame(5, object: 8, deadline: 0, 0, 0, 0, UInt64(UInt32.max) + 1).record()))

    XCTAssertNil(PortSubmission(record: frame(4, object: 8, deadline: 1, 1000, 1, 0, 0).record()))
    XCTAssertNil(PortSubmission(record: frame(4, object: 8, deadline: 0, 1000, 65537, 0, 0).record()))
    XCTAssertNil(PortSubmission(record: frame(4, object: 8, deadline: 0, 1000, 1, 0, 65).record()))
  }

  func testChannelCallUsesExactParameterBlockShape() {
    guard let call = PortSubmission(record: frame(6, object: 8, deadline: 99, 4096, 64).record()),
      case .channelCall(let parameterBlock) = call.payload
    else {
      return XCTFail("call did not parse")
    }
    XCTAssertEqual(parameterBlock, 4096)
    XCTAssertNil(PortSubmission(record: frame(6, object: 8, deadline: 99, 0, 64).record()))
    XCTAssertNil(PortSubmission(record: frame(6, object: 8, deadline: 99, 4096, 63).record()))
    XCTAssertNil(PortSubmission(record: frame(6, object: 8, deadline: 99, 4096, 64, 1).record()))

    var words = [UInt64](repeating: 0, count: 8)
    guard let parameters = ChannelCallParameters(
      requestAddress: 1000, requestByteCount: 24,
      requestHandlesAddress: 2000, requestHandleCount: 2,
      responseAddress: 3000, responseByteCapacity: 0,
      responseHandlesAddress: 4000, responseHandleCapacity: 64)
    else { return XCTFail("parameters did not validate") }
    let wrote = words.withUnsafeMutableBufferPointer { parameters.write(into: $0) }
    XCTAssertTrue(wrote)
    let parsed = words.withUnsafeBufferPointer { ChannelCallParameters(words: $0) }
    XCTAssertNotNil(parsed)
    XCTAssertEqual(parsed?.requestByteCount, 24)
    XCTAssertEqual(parsed?.requestHandleCount, 2)
    XCTAssertEqual(parsed?.responseHandleCapacity, 64)

    words[1] = 23
    XCTAssertNil(words.withUnsafeBufferPointer { ChannelCallParameters(words: $0) })
    words[1] = 65537
    XCTAssertNil(words.withUnsafeBufferPointer { ChannelCallParameters(words: $0) })
    words[1] = 24
    words[3] = 65
    XCTAssertNil(words.withUnsafeBufferPointer { ChannelCallParameters(words: $0) })
    words[3] = 2
    words[5] = .max
    words[7] = UInt64(UInt32.max)
    XCTAssertNotNil(words.withUnsafeBufferPointer { ChannelCallParameters(words: $0) })
    words[7] = UInt64(UInt32.max) + 1
    XCTAssertNil(words.withUnsafeBufferPointer { ChannelCallParameters(words: $0) })
  }

  func testCoreSubmissionConstructorsRoundTripThroughTheRingWire() {
    guard let wait = PortSubmission.signalWait(key: 11, object: 4, mask: 5, options: .edge),
      let oneShot = PortSubmission.timerSet(key: 12, object: 4, first: 100, slack: 7, wake: true),
      let periodic = PortSubmission.timerSetPeriodic(
        key: 13, object: 4, first: 100, slack: 7, period: 50, wake: false),
      let write = PortSubmission.channelWrite(
        key: 14, object: 8, bytesAddress: 1000, byteCount: 65_536,
        handlesAddress: 2000, handleCount: 64),
      let read = PortSubmission.channelRead(
        key: 15, object: 8, bytesAddress: 3000, byteCapacity: .max,
        handlesAddress: 4000, handleCapacity: UInt64(UInt32.max)),
      let call = PortSubmission.channelCall(key: 16, object: 8, deadline: 99, parameterBlock: 4096)
    else { return XCTFail("a valid constructor refused its operation") }

    for submission in [wait, oneShot, periodic, write, read, call] {
      guard let reparsed = PortSubmission(record: submission.record()) else {
        XCTFail("an encoded submission did not reparse")
        continue
      }
      let original = submission.record()
      let again = reparsed.record()
      for word in 0..<32 { XCTAssertEqual(again.words[word], original.words[word]) }
    }
  }

  func testSubmissionConstructorsRejectTheSameMalformedShapesAsTheWireParser() {
    XCTAssertNil(PortSubmission.signalWait(key: 1, object: 4, mask: 0, options: .once))
    XCTAssertNil(PortSubmission.signalWait(key: 1, object: 0, mask: 1, options: .once))
    XCTAssertNil(PortSubmission.timerSetPeriodic(
      key: 1, object: 4, first: 1, slack: 0, period: 0, wake: false))
    XCTAssertNil(PortSubmission.channelWrite(
      key: 1, object: 4, bytesAddress: 0, byteCount: 65_537,
      handlesAddress: 0, handleCount: 0))
    XCTAssertNil(PortSubmission.channelRead(
      key: 1, object: 4, bytesAddress: 0, byteCapacity: 0,
      handlesAddress: 0, handleCapacity: UInt64(UInt32.max) + 1))
    XCTAssertNil(PortSubmission.channelCall(key: 1, object: 4, deadline: 0, parameterBlock: 0))
  }

  func testNamespaceOneSubmissionRoundTripsWithoutPerCallLaneDuplication() {
    let submission = PortCallSubmission(
      key: 77, call: 65_545, deadline: 123,
      operand0: 1, operand1: 2, operand2: 3, operand3: 4, operand4: 5)
    guard let record = submission.record(),
      let frame = PortSubmissionFrame(record: record),
      let reparsed = PortCallSubmission(frame: frame)
    else { return XCTFail("namespace-one submission did not encode") }
    XCTAssertEqual(reparsed, submission)
    XCTAssertEqual(PortSubmissionOpcode.namespace(frame.opcode), PortCallSubmission.namespace)
    XCTAssertEqual(frame.object, 1)
    XCTAssertEqual(frame.argument3, 5)
    XCTAssertNil(PortCallSubmission(
      key: 1, call: 0, deadline: 0,
      operand0: 0, operand1: 0, operand2: 0, operand3: 0, operand4: 0).record())
  }

  func testRingMappingInitializesExactHeaderAndEndpoints() {
    let count: UInt32 = 64
    let stride: UInt32 = 64
    let wideBytes = Int(RingFormat.records) + 2 * Int(count) * 128
    let wide = UnsafeMutableRawBufferPointer.allocate(byteCount: wideBytes, alignment: 4096)
    defer { wide.deallocate() }
    XCTAssertNil(RingMapping(initializing: wide, count: count, stride: 128))

    let bytes = Int(RingFormat.records) + 2 * Int(count) * Int(stride)
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    defer { raw.deallocate() }
    guard let mapping = RingMapping(initializing: raw, count: count, stride: stride) else {
      return XCTFail("mapping did not initialize")
    }
    if mapping.endpoint(completion: false, producer: true) == nil { XCTFail("endpoint missing") }
    if mapping.endpoint(completion: false, producer: false) == nil { XCTFail("endpoint missing") }
    if mapping.endpoint(completion: true, producer: true) == nil { XCTFail("endpoint missing") }
    if mapping.endpoint(completion: true, producer: false) == nil { XCTFail("endpoint missing") }
  }
}
