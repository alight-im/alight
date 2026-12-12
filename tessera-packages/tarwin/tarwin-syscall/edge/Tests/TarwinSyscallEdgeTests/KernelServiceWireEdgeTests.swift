import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class KernelServiceWireEdgeTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1000..<0x2000

  private func bytes(
    _ contents: [UInt8], address: UInt64 = 0x1000, count: UInt64? = nil,
    maximum: UInt64 = 64
  ) -> CopiedWireAssessment {
    contents.withUnsafeBytes { raw in
      assessCopiedBytesWire(
        address: address, byteCount: count ?? UInt64(contents.count), maximum: maximum,
        copied: raw, userRange: userRange)
    }
  }

  private func text(
    _ contents: [UInt8], address: UInt64 = 0x1000, count: UInt64? = nil,
    maximum: UInt64 = 64
  ) -> CopiedWireAssessment {
    contents.withUnsafeBytes { raw in
      assessCopiedTextWire(
        address: address, byteCount: count ?? UInt64(contents.count), maximum: maximum,
        copied: raw, userRange: userRange)
    }
  }

  func testCopiedByteAndTextFieldsSeparateCapSpanCopyAndEncoding() {
    XCTAssertEqual(bytes([1, 2, 3], maximum: 4), .valid)
    XCTAssertEqual(bytes([1, 2, 3], count: 5, maximum: 4), .refused(.tooLong))
    XCTAssertEqual(bytes([1], address: 0x1fff, count: 2), .refused(.invalidSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(text(Array("ok".utf8)), .valid)
    XCTAssertEqual(text([0xff], count: 1), .refused(.malformedUTF8))
    let missing = assessCopiedTextWire(
      address: 0x1000, byteCount: 1, maximum: 64, copied: nil, userRange: userRange)
    XCTAssertEqual(missing, .refused(.copyFailed))
    XCTAssertEqual(text([], address: .max, count: 0), .valid)
  }

  func testHandleCloseManyWireCountAlignmentAndExtent() {
    XCTAssertEqual(assessHandleCloseManyWire(address: .max, count: 0, userRange: userRange), .zeroLengthNoAccess)
    XCTAssertEqual(assessHandleCloseManyWire(address: 0x1000, count: 1, userRange: userRange), .valid(byteCount: 8))
    XCTAssertEqual(
      assessHandleCloseManyWire(address: 0x1000, count: 0x200, userRange: userRange),
      .valid(byteCount: 0x1000))
    XCTAssertEqual(
      assessHandleCloseManyWire(address: 0x1004, count: 1, userRange: userRange),
      .refused(.invalidSpan(.misaligned)))
    XCTAssertEqual(
      assessHandleCloseManyWire(address: 0x1ff8, count: 2, userRange: userRange),
      .refused(.invalidSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessHandleCloseManyWire(address: 0x1000, count: UInt64(UInt32.max) + 1, userRange: userRange),
      .refused(.tooMany(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessHandleCloseManyWire(address: 0x1000, count: 1, userRange: 0x1000..<0x1000),
      .refused(.invalidSpan(.emptyUserRange)))
  }

  func testEventWireMasksAreWidthExactAndVocabularyExact() {
    XCTAssertEqual(assessEventCreateWire(initialWord: 0xff00_0008), .valid(mask: 0xff00_0008))
    XCTAssertEqual(assessEventCreateWire(initialWord: 0), .valid(mask: 0))
    XCTAssertEqual(assessEventCreateWire(initialWord: 0x1_0000_0000), .refused(.maskNotUInt32))
    XCTAssertEqual(assessEventCreateWire(initialWord: 4), .refused(.reservedBits(4)))
    XCTAssertEqual(assessObjectSignalWire(setWord: 8, clearWord: 0x1000), .valid(mask: 8))
    XCTAssertEqual(assessObjectSignalWire(setWord: 8, clearWord: 0x1_0000_0000), .refused(.maskNotUInt32))
    XCTAssertEqual(assessEventSignalUpdateWire(setWord: 0xff00_0008, clearWord: 8), .valid(mask: 0xff00_0008))
    XCTAssertEqual(
      assessEventSignalUpdateWire(setWord: 8, clearWord: 4), .refused(.reservedBits(4)))
  }

  func testThreadPolicyWireValidation() {
    for qos in UInt64(0)...5 {
      XCTAssertEqual(assessThreadSetQosWire(qos), .validQos(UInt32(qos)))
    }
    XCTAssertEqual(assessThreadSetQosWire(6), .refused(.unknownQos(6)))
    XCTAssertEqual(assessThreadSetQosWire(0x1_0000_0000), .refused(.qosNotUInt32))
    XCTAssertEqual(
      assessThreadRealtimeWire(period: 100, computation: 40, constraint: 60),
      .validRealtime(period: 100, computation: 40, constraint: 60))
    XCTAssertEqual(
      assessThreadRealtimeWire(period: 100, computation: 0, constraint: 100),
      .validRealtime(period: 100, computation: 0, constraint: 100))
    XCTAssertEqual(assessThreadRealtimeWire(period: 0, computation: 0, constraint: 0), .refused(.zeroPeriod))
    XCTAssertEqual(
      assessThreadRealtimeWire(period: 100, computation: 61, constraint: 60),
      .refused(.computationExceedsConstraint))
    XCTAssertEqual(
      assessThreadRealtimeWire(period: 100, computation: 60, constraint: 101),
      .refused(.constraintExceedsPeriod))
  }

  private func putWire64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
    for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
  }

  private func putWire32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
    for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8)) }
  }

  private func spawnOptions(
    stackSize: UInt64 = 65_536, guardSize: UInt64 = 16_384, qos: UInt32 = 4,
    flags: UInt32 = 0, nameAddress: UInt64 = 0x1800, nameCount: UInt64 = 4
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 40)
    putWire64(stackSize, into: &bytes, at: 0)
    putWire64(guardSize, into: &bytes, at: 8)
    putWire32(qos, into: &bytes, at: 16)
    putWire32(flags, into: &bytes, at: 20)
    putWire64(nameAddress, into: &bytes, at: 24)
    putWire64(nameCount, into: &bytes, at: 32)
    return bytes
  }

  private func spawnAssessment(
    entry: UInt64 = 0x4000, optionsAddress: UInt64 = 0x1000,
    options: [UInt8], name: [UInt8]
  ) -> ThreadSpawnWireAssessment {
    options.withUnsafeBytes { optionsRaw in
      name.withUnsafeBytes { nameRaw in
        assessThreadSpawnWire(
          entry: entry, optionsAddress: optionsAddress,
          optionsCopied: optionsRaw, nameCopied: nameRaw, userRange: userRange)
      }
    }
  }

  func testThreadSpawnWireRecordNameAndFailureOrdering() {
    let valid = spawnAssessment(options: spawnOptions(flags: 1), name: Array("main".utf8))
    XCTAssertEqual(
      valid,
      .valid(ThreadSpawnOptionsWireFacts(
        stackSize: 65_536, guardSize: 16_384, qos: 4, flags: 1,
        nameAddress: 0x1800, nameByteCount: 4)))
    XCTAssertEqual(
      spawnAssessment(options: spawnOptions(nameAddress: 0, nameCount: 0), name: []),
      .valid(ThreadSpawnOptionsWireFacts(
        stackSize: 65_536, guardSize: 16_384, qos: 4, flags: 0,
        nameAddress: 0, nameByteCount: 0)))
    XCTAssertEqual(
      spawnAssessment(entry: 0, optionsAddress: 0, options: spawnOptions(), name: []),
      .refused(.zeroEntry))
    XCTAssertEqual(
      spawnAssessment(optionsAddress: 0x1ff0, options: spawnOptions(), name: []),
      .refused(.invalidOptionsSpan(.extendsBeyondUserEnd)))
    let missingOptions = [UInt8]().withUnsafeBytes { empty in
      assessThreadSpawnWire(
        entry: 0x4000, optionsAddress: 0x1000,
        optionsCopied: nil, nameCopied: empty, userRange: userRange)
    }
    XCTAssertEqual(missingOptions, .refused(.optionsCopyFailed))
    XCTAssertEqual(
      spawnAssessment(options: spawnOptions(qos: 6), name: []), .refused(.unknownQos(6)))
    XCTAssertEqual(
      spawnAssessment(options: spawnOptions(flags: 2), name: []), .refused(.unknownFlags(2)))
    XCTAssertEqual(
      spawnAssessment(options: spawnOptions(nameCount: 65), name: []), .refused(.nameTooLong))
    XCTAssertEqual(
      spawnAssessment(options: spawnOptions(nameAddress: 0, nameCount: 1), name: [65]),
      .refused(.nonzeroLengthNullName))
    XCTAssertEqual(
      spawnAssessment(options: spawnOptions(nameAddress: 0x1fff, nameCount: 2), name: [65, 65]),
      .refused(.invalidNameSpan(.extendsBeyondUserEnd)))
    let missingName = spawnOptions().withUnsafeBytes { optionsRaw in
      assessThreadSpawnWire(
        entry: 0x4000, optionsAddress: 0x1000,
        optionsCopied: optionsRaw, nameCopied: nil, userRange: userRange)
    }
    XCTAssertEqual(missingName, .refused(.nameCopyFailed))
    XCTAssertEqual(
      spawnAssessment(options: spawnOptions(), name: [0xff, 0xff, 0xff, 0xff]),
      .refused(.malformedUTF8))
  }

  func testSystemInfoWireTopicsVersionsAndValidatedOutputExtent() {
    XCTAssertEqual(
      assessSystemInfoWire(
        topicWord: 4, versionWord: 1, address: 0x1000, available: 4096, userRange: userRange),
      .valid(topic: 4, requiredBytes: 96, validatedBytes: 96))
    XCTAssertEqual(
      assessSystemInfoWire(
        topicWord: 0, versionWord: 1, address: .max, available: 0, userRange: userRange),
      .valid(topic: 0, requiredBytes: 32, validatedBytes: 0))
    XCTAssertEqual(
      assessSystemInfoWire(
        topicWord: 0, versionWord: 1, address: 0x1000, available: 16, userRange: userRange),
      .valid(topic: 0, requiredBytes: 32, validatedBytes: 16))
    XCTAssertEqual(
      assessSystemInfoWire(
        topicWord: 5, versionWord: 1, address: 0xfff, available: 32, userRange: userRange),
      .refused(.invalidOutputSpan(.belowUserRange)))
    XCTAssertEqual(
      assessSystemInfoWire(
        topicWord: 6, versionWord: 1, address: 0x1000, available: 32, userRange: userRange),
      .refused(.unknownTopic(6)))
    XCTAssertEqual(
      assessSystemInfoWire(
        topicWord: 0x1_0000_0000, versionWord: 1, address: 0x1000, available: 32,
        userRange: userRange),
      .refused(.topicNotUInt32))
    XCTAssertEqual(
      assessSystemInfoWire(
        topicWord: 0, versionWord: 2, address: 0x1000, available: 32, userRange: userRange),
      .refused(.unknownVersion(2)))
    XCTAssertEqual(
      assessSystemInfoWire(
        topicWord: 0, versionWord: 0x1_0000_0000, address: 0x1000, available: 32,
        userRange: userRange),
      .refused(.versionNotUInt32))
  }

  func testTimeAndClockWireValidation() {
    for selector in UInt64(0)...4 {
      XCTAssertEqual(assessTimeClockSelectorWire(selector), .validSelector(UInt32(selector)))
    }
    XCTAssertEqual(assessTimeClockSelectorWire(5), .refused(.unknownSelector(5)))
    XCTAssertEqual(assessTimeClockSelectorWire(0x1_0000_0000), .refused(.selectorNotUInt32))
    XCTAssertEqual(assessTimeRealtimeDetailsWire(address: 0x1000, userRange: userRange), .validOutput)
    XCTAssertEqual(
      assessTimeRealtimeDetailsWire(address: 0x1ff0, userRange: userRange),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(assessClockSourceWire(0), .validControl)
    XCTAssertEqual(assessClockSourceWire(1), .validControl)
    XCTAssertEqual(assessClockSourceWire(2), .refused(.unknownSource(2)))
    XCTAssertEqual(assessClockLeapKindWire(0), .validControl)
    XCTAssertEqual(assessClockLeapKindWire(1), .validControl)
    XCTAssertEqual(assessClockLeapKindWire(2), .refused(.unknownLeapKind(2)))
  }

  private func logAssessment(
    level: UInt64 = 3,
    subsystem: [UInt8], subsystemCount: UInt64? = nil, subsystemAddress: UInt64 = 0x1000,
    category: [UInt8], categoryCount: UInt64? = nil, categoryAddress: UInt64 = 0x1100,
    message: [UInt8], messageCount: UInt64? = nil, messageAddress: UInt64 = 0x1200
  ) -> LogWireAssessment {
    subsystem.withUnsafeBytes { subsystemRaw in
      category.withUnsafeBytes { categoryRaw in
        message.withUnsafeBytes { messageRaw in
          assessLogWriteWire(
            levelWord: level,
            subsystemAddress: subsystemAddress,
            subsystemCount: subsystemCount ?? UInt64(subsystem.count),
            subsystemCopied: subsystemRaw,
            categoryAddress: categoryAddress,
            categoryCount: categoryCount ?? UInt64(category.count),
            categoryCopied: categoryRaw,
            messageAddress: messageAddress,
            messageCount: messageCount ?? UInt64(message.count),
            messageCopied: messageRaw,
            userRange: userRange)
        }
      }
    }
  }

  func testLogWriteWireFieldsInProductionOrder() {
    let subsystem = Array("sys".utf8), category = Array("cat".utf8), message = Array("hello".utf8)
    XCTAssertEqual(
      logAssessment(subsystem: subsystem, category: category, message: message), .valid(level: 3))
    XCTAssertEqual(
      logAssessment(level: 0x1_0000_0000, subsystem: subsystem, category: category, message: message),
      .refused(.levelNotUInt32))
    XCTAssertEqual(
      logAssessment(level: 7, subsystem: subsystem, category: category, message: message),
      .refused(.unknownLevel(7)))
    XCTAssertEqual(
      logAssessment(
        subsystem: [65], subsystemCount: 65, category: [0xff], message: message),
      .refused(.field(.subsystem, .tooLong)))
    XCTAssertEqual(
      logAssessment(
        subsystem: subsystem, category: [65], categoryCount: 65, message: [0xff]),
      .refused(.field(.category, .tooLong)))
    XCTAssertEqual(
      logAssessment(subsystem: [0xff], category: category, message: message),
      .refused(.field(.subsystem, .malformedUTF8)))
    XCTAssertEqual(
      logAssessment(subsystem: subsystem, category: [0xff], message: message),
      .refused(.field(.category, .malformedUTF8)))
    XCTAssertEqual(
      logAssessment(subsystem: subsystem, category: category, message: [0xff]),
      .refused(.field(.message, .malformedUTF8)))
    XCTAssertEqual(
      logAssessment(
        subsystem: subsystem, category: category, message: [65], messageCount: 4097),
      .refused(.field(.message, .tooLong)))
    XCTAssertEqual(
      logAssessment(
        subsystem: subsystem, category: category, message: [65], messageCount: 2, messageAddress: 0x1fff),
      .refused(.field(.message, .invalidSpan(.extendsBeyondUserEnd))))
    // Every copy edge precedes every encoding edge: a later bad copy hides
    // malformed text in an earlier already copied field.
    XCTAssertEqual(
      logAssessment(
        subsystem: [0xff], category: category, message: [65], messageCount: 2, messageAddress: 0x1fff),
      .refused(.field(.message, .invalidSpan(.extendsBeyondUserEnd))))
  }

  func testPowerReadAndWakeLockWireValidation() {
    XCTAssertEqual(assessPowerReadWire(address: 0x1000, userRange: userRange), .valid)
    XCTAssertEqual(
      assessPowerReadWire(address: 0x1fc1, userRange: userRange),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
    for kind in UInt64(0)...3 {
      XCTAssertEqual(
        assessWakeLockAcquireWire(
          kindWord: kind, reasonAddress: 0x1000, reasonCount: 64, userRange: userRange),
        .validKind(UInt32(kind)))
    }
    XCTAssertEqual(
      assessWakeLockAcquireWire(
        kindWord: 0x1_0000_0000, reasonAddress: 0x1000, reasonCount: 0, userRange: userRange),
      .refused(.kindNotUInt32))
    XCTAssertEqual(
      assessWakeLockAcquireWire(
        kindWord: 4, reasonAddress: 0x1000, reasonCount: 0, userRange: userRange),
      .refused(.unknownKind(4)))
    XCTAssertEqual(
      assessWakeLockAcquireWire(
        kindWord: 0, reasonAddress: 0x1000, reasonCount: 65, userRange: userRange),
      .refused(.reasonTooLong))
    XCTAssertEqual(
      assessWakeLockAcquireWire(
        kindWord: 0, reasonAddress: 0x1fff, reasonCount: 2, userRange: userRange),
      .refused(.invalidReasonSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessWakeLockAcquireWire(
        kindWord: 0, reasonAddress: .max, reasonCount: 0, userRange: userRange),
      .validKind(0))
  }

  private func traceEventAssessment(
    category: [UInt8], categoryCount: UInt64? = nil, categoryAddress: UInt64 = 0x1000,
    name: [UInt8], nameCount: UInt64? = nil, nameAddress: UInt64 = 0x1100,
    arguments: [UInt8], argumentsCount: UInt64? = nil, argumentsAddress: UInt64 = 0x1200
  ) -> TraceWireAssessment {
    category.withUnsafeBytes { categoryRaw in
      name.withUnsafeBytes { nameRaw in
        arguments.withUnsafeBytes { argumentsRaw in
          assessTraceEventWire(
            categoryAddress: categoryAddress,
            categoryCount: categoryCount ?? UInt64(category.count),
            categoryCopied: categoryRaw,
            nameAddress: nameAddress,
            nameCount: nameCount ?? UInt64(name.count),
            nameCopied: nameRaw,
            argumentsAddress: argumentsAddress,
            argumentsCount: argumentsCount ?? UInt64(arguments.count),
            argumentsCopied: argumentsRaw,
            userRange: userRange)
        }
      }
    }
  }

  private func traceCounterAssessment(
    category: [UInt8], categoryCount: UInt64? = nil,
    name: [UInt8], nameCount: UInt64? = nil
  ) -> TraceWireAssessment {
    category.withUnsafeBytes { categoryRaw in
      name.withUnsafeBytes { nameRaw in
        assessTraceCounterWire(
          categoryAddress: 0x1000,
          categoryCount: categoryCount ?? UInt64(category.count),
          categoryCopied: categoryRaw,
          nameAddress: 0x1100,
          nameCount: nameCount ?? UInt64(name.count),
          nameCopied: nameRaw,
          userRange: userRange)
      }
    }
  }

  func testTraceCategoryEventCounterAndFlowWireValidation() {
    let category = Array("cat".utf8), name = Array("event".utf8)
    XCTAssertEqual(
      category.withUnsafeBytes { raw in
        assessTraceCategoryWire(
          address: 0x1000, byteCount: UInt64(category.count), copied: raw, userRange: userRange)
      }, .valid)
    XCTAssertEqual(
      traceEventAssessment(category: category, name: name, arguments: [0, 0xff, 3]), .valid)
    XCTAssertEqual(
      traceEventAssessment(category: [0xff], name: name, arguments: []),
      .refused(.field(.category, .malformedUTF8)))
    XCTAssertEqual(
      traceEventAssessment(category: category, name: [0xff], arguments: []),
      .refused(.field(.name, .malformedUTF8)))
    XCTAssertEqual(
      traceEventAssessment(category: category, name: name, arguments: [65], argumentsCount: 4097),
      .refused(.field(.arguments, .tooLong)))
    XCTAssertEqual(
      traceEventAssessment(
        category: category, name: name, arguments: [65], argumentsCount: 2, argumentsAddress: 0x1fff),
      .refused(.field(.arguments, .invalidSpan(.extendsBeyondUserEnd))))
    XCTAssertEqual(
      traceEventAssessment(
        category: category, name: [0xff], arguments: [65], argumentsCount: 2, argumentsAddress: 0x1fff),
      .refused(.field(.arguments, .invalidSpan(.extendsBeyondUserEnd))))
    XCTAssertEqual(traceCounterAssessment(category: category, name: name), .valid)
    XCTAssertEqual(
      traceCounterAssessment(category: category, name: [65], nameCount: 129),
      .refused(.field(.name, .tooLong)))
    for phase in UInt64(0)...2 {
      let assessed = category.withUnsafeBytes { categoryRaw in
        name.withUnsafeBytes { nameRaw in
          assessTraceFlowWire(
            categoryAddress: 0x1000, categoryCount: UInt64(category.count),
            categoryCopied: categoryRaw,
            nameAddress: 0x1100, nameCount: UInt64(name.count), nameCopied: nameRaw,
            phaseWord: phase, userRange: userRange)
        }
      }
      XCTAssertEqual(assessed, .validFlowPhase(UInt32(phase)))
    }
    let badPhase = category.withUnsafeBytes { categoryRaw in
      name.withUnsafeBytes { nameRaw in
        assessTraceFlowWire(
          categoryAddress: 0x1000, categoryCount: UInt64(category.count),
          categoryCopied: categoryRaw,
          nameAddress: 0x1100, nameCount: UInt64(name.count), nameCopied: nameRaw,
          phaseWord: 3, userRange: userRange)
      }
    }
    XCTAssertEqual(badPhase, .refused(.unknownFlowPhase(3)))
    let badPhaseBeforeMalformedName = [UInt8(0xff)].withUnsafeBytes { nameRaw in
      category.withUnsafeBytes { categoryRaw in
        assessTraceFlowWire(
          categoryAddress: 0x1000, categoryCount: UInt64(category.count),
          categoryCopied: categoryRaw,
          nameAddress: 0x1100, nameCount: 1, nameCopied: nameRaw,
          phaseWord: 3, userRange: userRange)
      }
    }
    XCTAssertEqual(badPhaseBeforeMalformedName, .refused(.unknownFlowPhase(3)))
    let widePhase = category.withUnsafeBytes { categoryRaw in
      name.withUnsafeBytes { nameRaw in
        assessTraceFlowWire(
          categoryAddress: 0x1000, categoryCount: UInt64(category.count),
          categoryCopied: categoryRaw,
          nameAddress: 0x1100, nameCount: UInt64(name.count), nameCopied: nameRaw,
          phaseWord: 0x1_0000_0000, userRange: userRange)
      }
    }
    XCTAssertEqual(widePhase, .refused(.flowPhaseNotUInt32))
  }
}
