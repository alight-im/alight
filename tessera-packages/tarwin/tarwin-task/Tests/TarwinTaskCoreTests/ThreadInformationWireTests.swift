import TarwinTaskCore
import Testing

private func wireTestThreadInformation(
  state: ThreadExecutionVisibleState = .running,
  qos: UInt32 = 3,
  exitCode: Int64 = 0,
  cpuTime: UInt64 = 987_654_321
) -> ThreadInformation {
  ThreadInformation(
    threadId: 0x0123_4567_89ab_cdef,
    processId: 0x1020_3040_5060_7080,
    state: state,
    qos: qos,
    exitCode: exitCode,
    cpuTime: cpuTime)
}

private func storeThreadReferenceUInt32(_ value: UInt32, into output: inout [UInt8], at offset: Int) {
  output[offset] = UInt8(truncatingIfNeeded: value)
  output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
  output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
  output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
}

private func storeThreadReferenceUInt64(_ value: UInt64, into output: inout [UInt8], at offset: Int) {
  storeThreadReferenceUInt32(UInt32(truncatingIfNeeded: value), into: &output, at: offset)
  storeThreadReferenceUInt32(UInt32(truncatingIfNeeded: value >> 32), into: &output, at: offset + 4)
}

@Test func threadInformationWireRoundTripsAndMatchesTheVersionOneLayout() {
  let information = wireTestThreadInformation(
    state: .terminated, qos: 5, exitCode: -23, cpuTime: 123_456_789)
  var output = [UInt8](repeating: 0, count: ThreadInformationWire.byteCount)
  output.withUnsafeMutableBytes { bytes in
    #expect(ThreadInformationWire.write(information, into: bytes) == .written)
  }

  var reference = [UInt8](repeating: 0, count: ThreadInformationWire.byteCount)
  storeThreadReferenceUInt64(information.threadId, into: &reference, at: 0)
  storeThreadReferenceUInt64(information.processId, into: &reference, at: 8)
  storeThreadReferenceUInt32(3, into: &reference, at: 16)
  storeThreadReferenceUInt32(5, into: &reference, at: 20)
  storeThreadReferenceUInt64(UInt64(bitPattern: information.exitCode), into: &reference, at: 24)
  storeThreadReferenceUInt64(information.cpuTime, into: &reference, at: 32)
  #expect(output == reference)

  output.withUnsafeBytes { bytes in
    #expect(ThreadInformationWire.parse(bytes) == .valid(information))
  }
}

@Test func threadInformationWireRefusesMalformedInputWithoutInventingState() {
  var output = [UInt8](repeating: 0, count: ThreadInformationWire.byteCount)
  output.withUnsafeMutableBytes { bytes in
    #expect(ThreadInformationWire.write(wireTestThreadInformation(), into: bytes) == .written)
  }

  output.dropLast().withUnsafeBytes { bytes in
    #expect(ThreadInformationWire.parse(bytes) == .refused(.shortInput))
  }

  var unknownState = output
  unknownState[16] = 9
  unknownState.withUnsafeBytes { bytes in
    #expect(ThreadInformationWire.parse(bytes) == .refused(.unknownState(9)))
  }

  var unknownQoS = output
  unknownQoS[20] = 6
  unknownQoS.withUnsafeBytes { bytes in
    #expect(ThreadInformationWire.parse(bytes) == .refused(.unknownQoS(6)))
  }

  var nonzeroReserved = output
  nonzeroReserved[40] = 1
  nonzeroReserved.withUnsafeBytes { bytes in
    #expect(ThreadInformationWire.parse(bytes) == .refused(.nonzeroReserved))
  }
}

@Test func threadInformationWireRefusesUndersizedOutputWithoutMutation() {
  var output = [UInt8](repeating: 0xa5, count: ThreadInformationWire.byteCount - 1)
  let before = output
  output.withUnsafeMutableBytes { bytes in
    #expect(ThreadInformationWire.write(wireTestThreadInformation(), into: bytes) == .outputTooSmall)
  }
  #expect(output == before)
}

@Test func threadInformationWireRefusesAQosOutsideTheClosedDomainWithoutMutation() {
  var output = [UInt8](repeating: 0xa5, count: ThreadInformationWire.byteCount)
  let before = output
  output.withUnsafeMutableBytes { bytes in
    #expect(
      ThreadInformationWire.write(wireTestThreadInformation(qos: 6), into: bytes)
        == .invalidQoS(6))
  }
  #expect(output == before)
}

@Test func threadInformationProjectionUsesTheSnapshotAndImmutableProcessIdentity() {
  let token = ThreadExecutionToken(id: 77, generation: 3)!
  let snapshot = ThreadExecutionSnapshot(
    token: token,
    phase: .running,
    endCause: nil,
    isa: .aarch64,
    threadPointer: 0x9000,
    exitCode: -9,
    visibleState: .blocked,
    requestedQoS: 4,
    cpuTime: 55)
  #expect(
    ThreadInformation(snapshot: snapshot, processId: 44)
      == ThreadInformation(
        threadId: 77, processId: 44, state: .blocked, qos: 4, exitCode: -9, cpuTime: 55))
}

@Test func threadInformationWireEncodingAndValidationStayBounded() {
  let information = wireTestThreadInformation(state: .terminated, qos: 5, exitCode: 19)
  var output = [UInt8](repeating: 0, count: ThreadInformationWire.byteCount)
  measureKernelOperations {
    var written = 0
    var parsed = 0
    for _ in 0..<512 {
      output.withUnsafeMutableBytes { bytes in
        if ThreadInformationWire.write(information, into: bytes) == .written { written += 1 }
      }
      output.withUnsafeBytes { bytes in
        if case .valid(let decoded) = ThreadInformationWire.parse(bytes), decoded == information {
          parsed += 1
        }
      }
    }
    #expect(written == 512)
    #expect(parsed == 512)
  }
}
