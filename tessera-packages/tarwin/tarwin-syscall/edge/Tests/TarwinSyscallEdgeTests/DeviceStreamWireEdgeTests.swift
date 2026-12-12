import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class DeviceStreamWireEdgeTests: XCTestCase {
  private let user: Range<UInt64> = 0x1000..<0x1_0000
  private let descriptorAddress: UInt64 = 0x2000
  private let buffersAddress: UInt64 = 0x3000
  private let packetAddress: UInt64 = 0x4000
  private let eventAddress: UInt64 = 0x5000
  private let ceiling = UInt64(64 * 1024 * 1024)

  private func descriptorWords(
    deviceClass: UInt64 = 1,
    deviceId: UInt64 = 7,
    count: UInt64 = 4,
    size: UInt64 = 4096,
    flags: UInt64 = 0,
    formatTail: UInt64 = 0
  ) -> [UInt64] {
    [
      deviceClass, deviceId, (count & 0xffff_ffff) | ((size & 0xffff_ffff) << 32), flags,
      0, 0, 0, formatTail, 0, 0, 0, 0,
    ]
  }

  private func descriptorAssessment(
    words: [UInt64]? = nil,
    address: UInt64? = nil
  ) -> DeviceStreamDescriptorWireAssessment {
    let words = words ?? descriptorWords()
    return words.withUnsafeBytes {
      assessDeviceStreamDescriptorWire(
        address: address ?? descriptorAddress, copied: $0, userRange: user)
    }
  }

  private func failedDescriptorAssessment(
    address: UInt64? = nil
  ) -> DeviceStreamDescriptorWireAssessment {
    assessDeviceStreamDescriptorWire(
      address: address ?? descriptorAddress, copied: nil, userRange: user)
  }

  private func packetWords(
    timestamp: UInt64 = 99,
    length: UInt64 = 128,
    flags: UInt64 = 3,
    sequence: UInt64 = 77,
    reserved: UInt64 = 0
  ) -> [UInt64] {
    [timestamp, (length & 0xffff_ffff) | ((flags & 0xffff_ffff) << 32), sequence, reserved]
  }

  private func packetAssessment(
    words: [UInt64]? = nil,
    address: UInt64? = nil
  ) -> DeviceStreamPacketWireAssessment {
    let words = words ?? packetWords()
    return words.withUnsafeBytes {
      assessDeviceStreamPacketWire(
        address: address ?? packetAddress, copied: $0, userRange: user)
    }
  }

  private func createAssessment(
    descriptor: [UInt64]? = nil,
    descriptorAddress: UInt64? = nil,
    descriptorCopy: Bool = true,
    names: [UInt64]? = nil,
    buffersAddress: UInt64? = nil
  ) -> DeviceStreamCreateWireAssessment {
    let descriptor = descriptor ?? descriptorWords()
    let names = names ?? [11, 12, 13, 14]
    if descriptorCopy {
      return descriptor.withUnsafeBytes { descriptorBytes in
        names.withUnsafeBufferPointer { buffer in
          assessDeviceStreamCreateWire(
            descriptorAddress: descriptorAddress ?? self.descriptorAddress,
            descriptorCopied: descriptorBytes,
            buffersAddress: buffersAddress ?? self.buffersAddress,
            bufferNamesCopied: buffer,
            userRange: user)
        }
      }
    }
    return names.withUnsafeBufferPointer { buffer in
      assessDeviceStreamCreateWire(
        descriptorAddress: descriptorAddress ?? self.descriptorAddress,
        descriptorCopied: nil,
        buffersAddress: buffersAddress ?? self.buffersAddress,
        bufferNamesCopied: buffer,
        userRange: user)
    }
  }

  func testDescriptorWireDecodesExactGeometryAndOpaqueFormat() {
    let facts = DeviceStreamDescriptorWireFacts(
      deviceClass: 1, deviceId: 7, bufferCount: 4, bufferSize: 4096, flags: 3,
      isOutput: false)
    XCTAssertEqual(descriptorAssessment(words: descriptorWords(flags: 3, formatTail: .max)), .valid(facts))
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(deviceClass: 2, count: 2, size: ceiling)),
      .valid(
        DeviceStreamDescriptorWireFacts(
          deviceClass: 2, deviceId: 7, bufferCount: 2, bufferSize: UInt32(ceiling), flags: 0,
          isOutput: true)))
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(deviceClass: 4, count: 32)),
      .valid(
        DeviceStreamDescriptorWireFacts(
          deviceClass: 4, deviceId: 7, bufferCount: 32, bufferSize: 4096, flags: 0,
          isOutput: true)))
  }

  func testDescriptorWireRequiresAlignedWholeFixedRecordAndCopy() {
    XCTAssertEqual(
      descriptorAssessment(address: 0x0ff8),
      .refused(.invalidDescriptorSpan(.belowUserRange)))
    XCTAssertEqual(
      descriptorAssessment(address: 0x2001),
      .refused(.invalidDescriptorSpan(.misaligned)))
    XCTAssertEqual(
      descriptorAssessment(address: 0xffa8),
      .refused(.invalidDescriptorSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(failedDescriptorAssessment(), .refused(.descriptorCopyFailed))
  }

  func testDescriptorWireValidatesRingShapeAndReservedVocabulary() {
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(deviceClass: 5)),
      .refused(.unknownDeviceClass(5)))
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(deviceClass: .max)),
      .refused(.unknownDeviceClass(UInt32.max)))
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(count: 1)),
      .refused(.invalidBufferCount(1)))
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(count: 33)),
      .refused(.invalidBufferCount(33)))
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(size: 0)), .refused(.zeroBufferSize))
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(size: ceiling + 1)),
      .refused(.bufferSizeTooLarge(ceiling + 1)))
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(flags: 8)),
      .refused(.unknownFlags(8)))
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(flags: UInt64(1) << 32)),
      .refused(.nonzeroReservedWord))
    // Impossible fixed shape is malformed before the size range is considered.
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(count: 1, size: ceiling + 1)),
      .refused(.invalidBufferCount(1)))
    XCTAssertEqual(
      descriptorAssessment(words: descriptorWords(size: ceiling + 1, flags: 8)),
      .refused(.unknownFlags(8)))
  }

  func testCreateWireComposesDescriptorThenExactBufferVector() {
    let facts = DeviceStreamDescriptorWireFacts(
      deviceClass: 1, deviceId: 7, bufferCount: 4, bufferSize: 4096, flags: 0,
      isOutput: false)
    XCTAssertEqual(createAssessment(), .valid(facts))

    // The vector length comes from the copied descriptor, not from a caller
    // invariant independent of it.
    XCTAssertEqual(
      createAssessment(names: [11, 12, 13]),
      .refused(.buffers(.bufferCopyFailed)))
    XCTAssertEqual(
      createAssessment(descriptorCopy: false),
      .refused(.descriptor(.descriptorCopyFailed)))
    XCTAssertEqual(
      createAssessment(buffersAddress: 0x3001),
      .refused(.buffers(.invalidBufferSpan(.misaligned))))
    XCTAssertEqual(
      createAssessment(buffersAddress: 0xffe8),
      .refused(.buffers(.invalidBufferSpan(.extendsBeyondUserEnd))))

    // Descriptor refusal precedes every buffer-vector access or shape fact.
    XCTAssertEqual(
      createAssessment(descriptor: descriptorWords(count: 1), buffersAddress: 1),
      .refused(.descriptor(.invalidBufferCount(1))))
  }

  func testNextOutputIsFixedWordsOnlyWhenAnEventIsWritten() {
    XCTAssertEqual(
      assessDeviceStreamNextWire(outputAddress: 0, eventWillBeWritten: false, userRange: user),
      .noOutputAccessRequired)
    XCTAssertEqual(
      assessDeviceStreamNextWire(
        outputAddress: eventAddress, eventWillBeWritten: true, userRange: user),
      .validOutput)
    XCTAssertEqual(
      assessDeviceStreamNextWire(
        outputAddress: eventAddress + 1, eventWillBeWritten: true, userRange: user),
      .refusedInvalidOutputSpan(.misaligned))
    XCTAssertEqual(
      assessDeviceStreamNextWire(
        outputAddress: 0xff98, eventWillBeWritten: true, userRange: user),
      .refusedInvalidOutputSpan(.extendsBeyondUserEnd))
  }

  func testPacketWireDecodesOpaqueDataAndClosedMetadata() {
    XCTAssertEqual(
      packetAssessment(),
      .valid(DeviceStreamPacketWireFacts(timestamp: 99, length: 128, flags: 3, sequence: 77)))
    XCTAssertEqual(
      packetAssessment(words: packetWords(flags: 0xf)),
      .valid(DeviceStreamPacketWireFacts(timestamp: 99, length: 128, flags: 0xf, sequence: 77)))
    XCTAssertEqual(
      packetAssessment(words: packetWords(flags: 0x10)),
      .refused(.unknownFlags(0x10)))
    XCTAssertEqual(
      packetAssessment(words: packetWords(flags: .max)),
      .refused(.unknownFlags(UInt32.max & ~UInt32(0xf))))
    XCTAssertEqual(
      packetAssessment(words: packetWords(reserved: 1)), .refused(.nonzeroReservedWord))
    XCTAssertEqual(
      packetAssessment(address: packetAddress + 4),
      .refused(.invalidPacketSpan(.misaligned)))
    XCTAssertEqual(
      assessDeviceStreamPacketWire(address: packetAddress, copied: nil, userRange: user),
      .refused(.packetCopyFailed))
  }

  func testCompleteWireStatusVocabularyPrecedesPacketEvidence() {
    let packet = DeviceStreamPacketWireFacts(timestamp: 99, length: 128, flags: 3, sequence: 77)
    for (raw, status) in [(UInt64(0), DeviceStreamCompletionStatus.delivered), (UInt64(73), DeviceStreamCompletionStatus.overrun), (UInt64(74), DeviceStreamCompletionStatus.underrun)] {
      let words = packetWords()
      let assessment = words.withUnsafeBytes {
        assessDeviceStreamCompleteWire(
          packetAddress: packetAddress, packetCopied: $0, status: raw, userRange: user)
      }
      XCTAssertEqual(assessment, .valid(status: status, packet: packet))
    }

    // An invalid status is malformed before the packet address is copied.
    let badPacket = packetWords(reserved: 1)
    badPacket.withUnsafeBytes {
      XCTAssertEqual(
        assessDeviceStreamCompleteWire(
          packetAddress: 1, packetCopied: $0, status: 1, userRange: user),
        .refused(.unknownStatus(1)))
      XCTAssertEqual(
        assessDeviceStreamCompleteWire(
          packetAddress: packetAddress, packetCopied: $0, status: 72, userRange: user),
        .refused(.unknownStatus(72)))
      XCTAssertEqual(
        assessDeviceStreamCompleteWire(
          packetAddress: packetAddress, packetCopied: $0, status: .max, userRange: user),
        .refused(.unknownStatus(.max)))
      XCTAssertEqual(
        assessDeviceStreamCompleteWire(
          packetAddress: packetAddress, packetCopied: $0, status: 0, userRange: user),
        .refused(.packet(.nonzeroReservedWord)))
    }
  }

  func testLostWireFlagsAndNonemptyReportShape() {
    XCTAssertEqual(
      assessDeviceStreamLostWire(count: 1, flags: 0), .valid(count: 1, requeue: false))
    XCTAssertEqual(
      assessDeviceStreamLostWire(count: 0, flags: 1), .valid(count: 0, requeue: true))
    XCTAssertEqual(
      assessDeviceStreamLostWire(count: .max, flags: 1), .valid(count: .max, requeue: true))
    XCTAssertEqual(assessDeviceStreamLostWire(count: 0, flags: 0), .refused(.emptyReport))
    XCTAssertEqual(assessDeviceStreamLostWire(count: 1, flags: 2), .refused(.unknownFlags(2)))
    XCTAssertEqual(
      assessDeviceStreamLostWire(count: 1, flags: .max), .refused(.unknownFlags(.max - 1)))
  }

  private func configureAssessment(
    status: UInt64 = 0,
    descriptor: [UInt64]? = nil,
    names: [UInt64]? = nil,
    descriptorAddress: UInt64? = nil,
    buffersAddress: UInt64? = nil
  ) -> DeviceStreamConfigureWireAssessment {
    let descriptor = descriptor ?? descriptorWords()
    let names = names ?? [11, 12, 13, 14]
    return descriptor.withUnsafeBytes { descriptorBytes in
      names.withUnsafeBufferPointer { buffer in
        assessDeviceStreamConfigureWire(
          statusWord: status,
          descriptorAddress: descriptorAddress ?? self.descriptorAddress,
          descriptorCopied: descriptorBytes,
          buffersAddress: buffersAddress ?? self.buffersAddress,
          bufferNamesCopied: buffer,
          userRange: user)
      }
    }
  }

  func testConfigureRefusalFormNeverExaminesDescriptorOrBuffers() {
    XCTAssertEqual(configureAssessment(status: 1), .validRefusal(error: 1))
    XCTAssertEqual(
      configureAssessment(
        status: UInt64(UInt32.max), descriptorAddress: 0, buffersAddress: 0),
      .validRefusal(error: UInt32.max))
    XCTAssertEqual(
      configureAssessment(status: UInt64(UInt32.max) + 1),
      .refused(.statusNotUInt32(UInt64(UInt32.max) + 1)))
  }

  func testConfigureAcceptanceComposesCreateRingShape() {
    let facts = DeviceStreamDescriptorWireFacts(
      deviceClass: 1, deviceId: 7, bufferCount: 4, bufferSize: 4096, flags: 0,
      isOutput: false)
    XCTAssertEqual(configureAssessment(), .validAcceptance(facts))
    XCTAssertEqual(
      configureAssessment(descriptor: descriptorWords(flags: 8)),
      .refused(.descriptor(.unknownFlags(8))))
    XCTAssertEqual(
      configureAssessment(buffersAddress: 0x3001),
      .refused(.buffers(.invalidBufferSpan(.misaligned))))
    XCTAssertEqual(
      configureAssessment(names: [11, 12]),
      .refused(.buffers(.bufferCopyFailed)))
  }
}
