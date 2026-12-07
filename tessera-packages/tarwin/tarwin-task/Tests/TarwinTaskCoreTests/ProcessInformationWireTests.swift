import Testing
@testable import TarwinTaskCore

private func wireTestProcessInformation(
  state: ProcessExecutionVisibleState = .suspended,
  terminationReason: ProcessInformationTerminationReason? = nil
) -> ProcessInformation {
  ProcessInformation(
    processId: 0x0123_4567_89ab_cdef,
    jobId: 0x1020_3040_5060_7080,
    appId: 0xf0e0_d0c0_b0a0_9080,
    state: state,
    isMain: true,
    exitCode: -17,
    startTime: 1_234_567_890,
    cpuTime: 9_876_543_210,
    threadCount: 37,
    handleCount: 41,
    residentBytes: 123_456_789,
    mappedBytes: 987_654_321,
    terminationReason: terminationReason)
}

private func wireTestJobInformation() -> JobInformation {
  JobInformation(
    jobId: 0x1112_1314_1516_1718,
    parentJobId: 0x2122_2324_2526_2728,
    processCount: 19,
    childJobCount: 7,
    state: .killing,
    residentBytes: 456_789_123,
    cpuTime: 321_987_654)
}

private func storeReferenceUInt32(_ value: UInt32, into output: inout [UInt8], at offset: Int) {
  output[offset] = UInt8(truncatingIfNeeded: value)
  output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
  output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
  output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
}

private func storeReferenceUInt64(_ value: UInt64, into output: inout [UInt8], at offset: Int) {
  storeReferenceUInt32(UInt32(truncatingIfNeeded: value), into: &output, at: offset)
  storeReferenceUInt32(UInt32(truncatingIfNeeded: value >> 32), into: &output, at: offset + 4)
}

@Test func processInformationWireRoundTripsAndMatchesTheVersionOneLayout() {
  let information = wireTestProcessInformation()
  var output = [UInt8](repeating: 0, count: ProcessInformationWire.byteCount)
  output.withUnsafeMutableBytes { bytes in
    #expect(ProcessInformationWire.write(information, into: bytes) == .written)
  }

  var reference = [UInt8](repeating: 0, count: ProcessInformationWire.byteCount)
  storeReferenceUInt64(information.processId, into: &reference, at: 0)
  storeReferenceUInt64(information.jobId, into: &reference, at: 8)
  storeReferenceUInt64(information.appId, into: &reference, at: 16)
  storeReferenceUInt32(2, into: &reference, at: 24)
  reference[28] = 1
  storeReferenceUInt64(UInt64(bitPattern: information.exitCode), into: &reference, at: 32)
  storeReferenceUInt64(information.startTime, into: &reference, at: 40)
  storeReferenceUInt64(information.cpuTime, into: &reference, at: 48)
  storeReferenceUInt32(information.threadCount, into: &reference, at: 56)
  storeReferenceUInt32(information.handleCount, into: &reference, at: 60)
  storeReferenceUInt64(information.residentBytes, into: &reference, at: 64)
  storeReferenceUInt64(information.mappedBytes, into: &reference, at: 72)
  #expect(output == reference)

  output.withUnsafeBytes { bytes in
    #expect(ProcessInformationWire.parse(bytes) == .valid(information))
  }
}

@Test func terminatedProcessInformationWireRoundTripsItsMeaningfulReason() {
  let information = wireTestProcessInformation(state: .terminated, terminationReason: .jobKilled)
  var output = [UInt8](repeating: 0, count: ProcessInformationWire.byteCount)
  output.withUnsafeMutableBytes { bytes in
    #expect(ProcessInformationWire.write(information, into: bytes) == .written)
  }
  #expect(output[80] == 3)
  output.withUnsafeBytes { bytes in
    #expect(ProcessInformationWire.parse(bytes) == .valid(information))
  }
}

@Test func processInformationWireRefusesMalformedInputWithoutInventingState() {
  var output = [UInt8](repeating: 0, count: ProcessInformationWire.byteCount)
  output.withUnsafeMutableBytes { bytes in
    #expect(ProcessInformationWire.write(wireTestProcessInformation(), into: bytes) == .written)
  }

  output.dropLast().withUnsafeBytes { bytes in
    #expect(ProcessInformationWire.parse(bytes) == .refused(.shortInput))
  }

  var invalidIsMain = output
  invalidIsMain[28] = 2
  invalidIsMain.withUnsafeBytes { bytes in
    #expect(ProcessInformationWire.parse(bytes) == .refused(.invalidIsMain(2)))
  }

  var unknownState = output
  unknownState[24] = 9
  unknownState.withUnsafeBytes { bytes in
    #expect(ProcessInformationWire.parse(bytes) == .refused(.unknownState(9)))
  }

  var unknownReason = output
  unknownReason[80] = 9
  unknownReason.withUnsafeBytes { bytes in
    #expect(ProcessInformationWire.parse(bytes) == .refused(.unknownTerminationReason(9)))
  }

  var nonzeroReserved = output
  nonzeroReserved[88] = 1
  nonzeroReserved.withUnsafeBytes { bytes in
    #expect(ProcessInformationWire.parse(bytes) == .refused(.nonzeroReserved))
  }
}

@Test func jobInformationWireRoundTripsAndMatchesTheVersionOneLayout() {
  let information = wireTestJobInformation()
  var output = [UInt8](repeating: 0, count: JobInformationWire.byteCount)
  output.withUnsafeMutableBytes { bytes in
    #expect(JobInformationWire.write(information, into: bytes))
  }

  var reference = [UInt8](repeating: 0, count: JobInformationWire.byteCount)
  storeReferenceUInt64(information.jobId, into: &reference, at: 0)
  storeReferenceUInt64(information.parentJobId, into: &reference, at: 8)
  storeReferenceUInt32(information.processCount, into: &reference, at: 16)
  storeReferenceUInt32(information.childJobCount, into: &reference, at: 20)
  storeReferenceUInt32(1, into: &reference, at: 24)
  storeReferenceUInt64(information.residentBytes, into: &reference, at: 32)
  storeReferenceUInt64(information.cpuTime, into: &reference, at: 40)
  #expect(output == reference)

  output.withUnsafeBytes { bytes in
    #expect(JobInformationWire.parse(bytes) == .valid(information))
  }
}

@Test func jobInformationWireRefusesMalformedInputWithoutInventingState() {
  var output = [UInt8](repeating: 0, count: JobInformationWire.byteCount)
  output.withUnsafeMutableBytes { bytes in
    #expect(JobInformationWire.write(wireTestJobInformation(), into: bytes))
  }

  output.dropLast().withUnsafeBytes { bytes in
    #expect(JobInformationWire.parse(bytes) == .refused(.shortInput))
  }

  var unknownState = output
  unknownState[24] = 9
  unknownState.withUnsafeBytes { bytes in
    #expect(JobInformationWire.parse(bytes) == .refused(.unknownState(9)))
  }

  var nonzeroReserved = output
  nonzeroReserved[28] = 1
  nonzeroReserved.withUnsafeBytes { bytes in
    #expect(JobInformationWire.parse(bytes) == .refused(.nonzeroReserved))
  }
}

@Test func informationWireWritesRefuseUndersizedOutputWithoutMutation() {
  var processOutput = [UInt8](repeating: 0xa5, count: ProcessInformationWire.byteCount - 1)
  let beforeProcess = processOutput
  processOutput.withUnsafeMutableBytes { bytes in
    #expect(
      ProcessInformationWire.write(wireTestProcessInformation(), into: bytes) == .outputTooSmall)
  }
  #expect(processOutput == beforeProcess)

  var inconsistentOutput = [UInt8](repeating: 0xa5, count: ProcessInformationWire.byteCount)
  let beforeInconsistent = inconsistentOutput
  let inconsistent = wireTestProcessInformation(state: .terminated, terminationReason: nil)
  inconsistentOutput.withUnsafeMutableBytes { bytes in
    #expect(
      ProcessInformationWire.write(inconsistent, into: bytes) == .terminatedWithoutReason)
  }
  #expect(inconsistentOutput == beforeInconsistent)

  var jobOutput = [UInt8](repeating: 0xa5, count: JobInformationWire.byteCount - 1)
  let beforeJob = jobOutput
  jobOutput.withUnsafeMutableBytes { bytes in
    #expect(!JobInformationWire.write(wireTestJobInformation(), into: bytes))
  }
  #expect(jobOutput == beforeJob)
}

@Test func informationWireEncodingAndValidationStayBounded() {
  let process = wireTestProcessInformation(state: .terminated, terminationReason: .outOfMemory)
  let job = wireTestJobInformation()
  var processOutput = [UInt8](repeating: 0, count: ProcessInformationWire.byteCount)
  var jobOutput = [UInt8](repeating: 0, count: JobInformationWire.byteCount)

  measureKernelOperations {
    var written = 0
    var parsed = 0
    for _ in 0..<256 {
      processOutput.withUnsafeMutableBytes { bytes in
        if ProcessInformationWire.write(process, into: bytes) == .written { written += 1 }
      }
      processOutput.withUnsafeBytes { bytes in
        if case .valid = ProcessInformationWire.parse(bytes) { parsed += 1 }
      }
      jobOutput.withUnsafeMutableBytes { bytes in
        if JobInformationWire.write(job, into: bytes) { written += 1 }
      }
      jobOutput.withUnsafeBytes { bytes in
        if case .valid = JobInformationWire.parse(bytes) { parsed += 1 }
      }
    }
    #expect(written == 512)
    #expect(parsed == 512)
  }
}
