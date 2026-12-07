import Testing
@testable import TarwinTaskCore

private func wirePolicyTestCeiling(
  memoryLimit: UInt64 = 1 << 30,
  qosCeiling: UInt8 = 4,
  cpuShare: UInt32 = 700,
  maximumProcesses: UInt32 = 128,
  maximumThreadsPerProcess: UInt32 = 512,
  maximumHandlesPerProcess: UInt32 = 1_024,
  denials: UInt32 = JobPolicy.denyNetwork
) -> JobPolicy {
  JobPolicy(
    memoryLimit: memoryLimit,
    jetsamBand: 3,
    qosCeiling: qosCeiling,
    cpuShare: cpuShare,
    cpuLimitPpb: 800_000_000,
    cpuWindowNS: 10_000_000,
    ioCeiling: 2,
    maximumProcesses: maximumProcesses,
    maximumThreadsPerProcess: maximumThreadsPerProcess,
    maximumHandlesPerProcess: maximumHandlesPerProcess,
    entitlementCeiling: 0xffff,
    killOnClose: false,
    denials: denials,
    realtimeLimitPpb: 900_000_000)!
}

private func wirePolicyRequest(
  maximumProcesses: UInt32 = 64,
  maximumThreadsPerProcess: UInt32 = 128,
  maximumHandlesPerProcess: UInt32 = 256,
  memoryLimit: UInt64 = 1 << 28,
  cpuShare: UInt32 = 200,
  qosCeiling: UInt8 = 2,
  denials: UInt32 = JobPolicy.denyLaunch
) -> JobPolicyWireRequest {
  JobPolicyWireRequest(
    maximumProcesses: maximumProcesses,
    maximumThreadsPerProcess: maximumThreadsPerProcess,
    maximumHandlesPerProcess: maximumHandlesPerProcess,
    memoryLimit: memoryLimit,
    cpuShare: cpuShare,
    qosCeiling: qosCeiling,
    denials: denials)!
}

private func storePolicyReferenceUInt32(_ value: UInt32, into output: inout [UInt8], at offset: Int) {
  output[offset] = UInt8(truncatingIfNeeded: value)
  output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
  output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
  output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
}

private func storePolicyReferenceUInt64(_ value: UInt64, into output: inout [UInt8], at offset: Int) {
  storePolicyReferenceUInt32(UInt32(truncatingIfNeeded: value), into: &output, at: offset)
  storePolicyReferenceUInt32(UInt32(truncatingIfNeeded: value >> 32), into: &output, at: offset + 4)
}

@Test func jobPolicyWireRoundTripsTheVersionOneLayoutExactly() {
  let request = wirePolicyRequest()
  var output = [UInt8](repeating: 0xaa, count: JobPolicyWire.byteCount)
  output.withUnsafeMutableBytes { bytes in
    #expect(JobPolicyWire.write(request, into: bytes))
  }

  var reference = [UInt8](repeating: 0, count: JobPolicyWire.byteCount)
  storePolicyReferenceUInt32(64, into: &reference, at: 0)
  storePolicyReferenceUInt32(128, into: &reference, at: 4)
  storePolicyReferenceUInt32(256, into: &reference, at: 8)
  storePolicyReferenceUInt64(1 << 28, into: &reference, at: 16)
  storePolicyReferenceUInt32(200, into: &reference, at: 24)
  storePolicyReferenceUInt32(2, into: &reference, at: 28)
  storePolicyReferenceUInt32(JobPolicy.denyLaunch, into: &reference, at: 32)
  #expect(output == reference)

  output.withUnsafeBytes { bytes in
    #expect(JobPolicyWire.parse(bytes) == .valid(request))
  }
}

@Test func jobPolicyWireRefusesMalformedInputBeforeNormalization() {
  var output = [UInt8](repeating: 0, count: JobPolicyWire.byteCount)
  output.withUnsafeMutableBytes { bytes in
    #expect(JobPolicyWire.write(wirePolicyRequest(), into: bytes))
  }

  let shortOutput = [UInt8](repeating: 0, count: JobPolicyWire.byteCount - 1)
  shortOutput.withUnsafeBytes { bytes in
    #expect(JobPolicyWire.parse(bytes) == .refused(.shortInput))
  }

  for (offset, issue) in [
    (12, JobPolicyWireIssue.nonzeroReserved),
    (36, .nonzeroReserved),
    (40, .nonzeroReserved),
    (48, .nonzeroReserved),
    (56, .nonzeroReserved),
  ] {
    var malformed = output
    malformed[offset] = 1
    malformed.withUnsafeBytes { bytes in
      #expect(JobPolicyWire.parse(bytes) == .refused(issue))
    }
  }

  func expectWord(_ value: UInt32, at offset: Int, equals issue: JobPolicyWireIssue) {
    var malformed = output
    storePolicyReferenceUInt32(value, into: &malformed, at: offset)
    malformed.withUnsafeBytes { bytes in
      #expect(JobPolicyWire.parse(bytes) == .refused(issue))
    }
  }
  expectWord(JobPolicyWire.maximumProcessCount + 1, at: 0, equals: .processCountOutOfRange(JobPolicyWire.maximumProcessCount + 1))
  expectWord(JobPolicyWire.maximumThreadCountPerProcess + 1, at: 4, equals: .threadCountOutOfRange(JobPolicyWire.maximumThreadCountPerProcess + 1))
  expectWord(JobPolicyWire.maximumHandleCountPerProcess + 1, at: 8, equals: .handleCountOutOfRange(JobPolicyWire.maximumHandleCountPerProcess + 1))
  expectWord(6, at: 28, equals: .qosOutOfRange(6))
  expectWord(1 << 3, at: 32, equals: .unknownDenials(1 << 3))
}

@Test func jobPolicyCreationResolvesInheritanceAndDefaultWidthsAgainstTheParent() {
  let parent = wirePolicyTestCeiling(maximumThreadsPerProcess: 300, maximumHandlesPerProcess: 900)
  let request = wirePolicyRequest(
    maximumProcesses: 0,
    maximumThreadsPerProcess: 0,
    maximumHandlesPerProcess: 0,
    memoryLimit: 0,
    cpuShare: 0,
    qosCeiling: 1,
    denials: JobPolicy.denyJIT)

  let normalized = request.tightenedPolicy(
    inheriting: parent,
    creating: true,
    defaultThreadsPerProcess: 512,
    defaultHandlesPerProcess: 1_024)
  #expect(normalized != nil)
  #expect(normalized?.maximumProcesses == 0)
  #expect(normalized?.maximumThreadsPerProcess == 300)
  #expect(normalized?.maximumHandlesPerProcess == 900)
  #expect(normalized?.memoryLimit == parent.memoryLimit)
  #expect(normalized?.cpuShare == parent.cpuShare)
  #expect(normalized?.qosCeiling == 1)
  #expect(normalized?.denials == JobPolicy.denyNetwork | JobPolicy.denyJIT)
  #expect(normalized?.cpuLimitPpb == parent.cpuLimitPpb)
  #expect(normalized?.realtimeLimitPpb == parent.realtimeLimitPpb)
}

@Test func jobPolicyReplacementRetainsWidthsAndRefusesEveryLooseningAxisAtomically() {
  let current = wirePolicyTestCeiling()
  let retaining = wirePolicyRequest(
    maximumProcesses: 64,
    maximumThreadsPerProcess: 0,
    maximumHandlesPerProcess: 0,
    memoryLimit: 0,
    cpuShare: 0,
    qosCeiling: 3,
    denials: JobPolicy.denyNetwork)
  let normalized = retaining.tightenedPolicy(
    inheriting: current,
    creating: false,
    defaultThreadsPerProcess: 1,
    defaultHandlesPerProcess: 1)
  #expect(normalized?.maximumThreadsPerProcess == current.maximumThreadsPerProcess)
  #expect(normalized?.maximumHandlesPerProcess == current.maximumHandlesPerProcess)
  #expect(normalized?.memoryLimit == current.memoryLimit)
  #expect(normalized?.cpuShare == current.cpuShare)

  #expect(wirePolicyRequest(maximumProcesses: 129).tightenedPolicy(
    inheriting: current, creating: false, defaultThreadsPerProcess: 1, defaultHandlesPerProcess: 1) == nil)
  #expect(wirePolicyRequest(maximumThreadsPerProcess: 513).tightenedPolicy(
    inheriting: current, creating: false, defaultThreadsPerProcess: 1, defaultHandlesPerProcess: 1) == nil)
  #expect(wirePolicyRequest(maximumHandlesPerProcess: 1_025).tightenedPolicy(
    inheriting: current, creating: false, defaultThreadsPerProcess: 1, defaultHandlesPerProcess: 1) == nil)
  #expect(wirePolicyRequest(memoryLimit: (1 << 30) + 1).tightenedPolicy(
    inheriting: current, creating: false, defaultThreadsPerProcess: 1, defaultHandlesPerProcess: 1) == nil)
  #expect(wirePolicyRequest(cpuShare: 701).tightenedPolicy(
    inheriting: current, creating: false, defaultThreadsPerProcess: 1, defaultHandlesPerProcess: 1) == nil)
  #expect(wirePolicyRequest(qosCeiling: 5).tightenedPolicy(
    inheriting: current, creating: false, defaultThreadsPerProcess: 1, defaultHandlesPerProcess: 1) == nil)
  #expect(wirePolicyRequest(denials: 0).tightenedPolicy(
    inheriting: current, creating: false, defaultThreadsPerProcess: 1, defaultHandlesPerProcess: 1) == nil)
}

@Test func jobPolicyWireDecodeAndNormalizeBenchmarkAtScale() {
  let ceiling = wirePolicyTestCeiling()
  var input = [UInt8](repeating: 0, count: JobPolicyWire.byteCount)
  input.withUnsafeMutableBytes { bytes in
    #expect(JobPolicyWire.write(wirePolicyRequest(), into: bytes))
  }
  var parsed = 0
  var normalized = 0
  input.withUnsafeBytes { bytes in
    for _ in 0..<20_000 {
      guard case .valid(let request) = JobPolicyWire.parse(bytes) else { continue }
      parsed += 1
      if request.tightenedPolicy(
        inheriting: ceiling,
        creating: true,
        defaultThreadsPerProcess: 256,
        defaultHandlesPerProcess: 512) != nil
      {
        normalized += 1
      }
    }
  }
  #expect(parsed == 20_000)
  #expect(normalized == 20_000)
}
