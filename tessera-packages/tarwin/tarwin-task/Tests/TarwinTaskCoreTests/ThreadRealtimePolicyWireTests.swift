import TarwinTaskCore
import Testing

private func storeRealtimeReferenceUInt32(_ value: UInt32, into output: inout [UInt8], at offset: Int) {
  output[offset] = UInt8(truncatingIfNeeded: value)
  output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
  output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
  output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
}

private func storeRealtimeReferenceUInt64(_ value: UInt64, into output: inout [UInt8], at offset: Int) {
  storeRealtimeReferenceUInt32(UInt32(truncatingIfNeeded: value), into: &output, at: offset)
  storeRealtimeReferenceUInt32(UInt32(truncatingIfNeeded: value >> 32), into: &output, at: offset + 4)
}

private func realtimePolicyWire(
  period: UInt64 = 10_000_000,
  computation: UInt64 = 1_000_000,
  constraint: UInt64 = 2_000_000
) -> [UInt8] {
  var output = [UInt8](repeating: 0, count: ThreadRealtimePolicyWire.byteCount)
  storeRealtimeReferenceUInt64(period, into: &output, at: 0)
  storeRealtimeReferenceUInt64(computation, into: &output, at: 8)
  storeRealtimeReferenceUInt64(constraint, into: &output, at: 16)
  return output
}

private func parseRealtimePolicy(_ wire: [UInt8]) -> ThreadRealtimePolicyWireAssessment {
  wire.withUnsafeBytes { bytes in
    ThreadRealtimePolicyWire.parse(bytes)
  }
}

@Test func realtimePolicyWireMatchesTheVersionOneReferenceLayout() {
  let wire = realtimePolicyWire(
    period: 0x1122_3344_5566_7788,
    computation: 0x0102_0304_0506_0708,
    constraint: 0x1022_3344_5566_7788)

  guard case .valid(let policy) = parseRealtimePolicy(wire) else {
    Issue.record("canonical realtime policy was refused")
    return
  }
  #expect(policy.period == 0x1122_3344_5566_7788)
  #expect(policy.computation == 0x0102_0304_0506_0708)
  #expect(policy.constraint == 0x1022_3344_5566_7788)
  #expect(policy.reservationPpb == 58_823_530)

  var encoded = [UInt8](repeating: 0xaa, count: ThreadRealtimePolicyWire.byteCount)
  let written = encoded.withUnsafeMutableBytes { output in
    ThreadRealtimePolicyWire.write(policy, into: output)
  }
  #expect(written)
  #expect(encoded == wire)
}

@Test func realtimePolicyWireUsesByteWiseLittleEndianLoads() {
  let wire = realtimePolicyWire(
    period: 0x1122_3344_5566_7788,
    computation: 0x0102_0304_0506_0708,
    constraint: 0x1022_3344_5566_7788)
  let padded = [UInt8(0)] + wire
  // Parse through a deliberately misaligned suffix. The exact byte count is
  // preserved while the base address is advanced by one.
  let assessment = padded.withUnsafeBytes { whole -> ThreadRealtimePolicyWireAssessment in
    let shifted = UnsafeRawBufferPointer(
      start: whole.baseAddress.map { $0.advanced(by: 1) }, count: ThreadRealtimePolicyWire.byteCount)
    return ThreadRealtimePolicyWire.parse(shifted)
  }
  guard case .valid(let policy) = assessment else {
    Issue.record("misaligned canonical realtime policy was refused")
    return
  }
  #expect(policy.period == 0x1122_3344_5566_7788)
  #expect(policy.computation == 0x0102_0304_0506_0708)
  #expect(policy.constraint == 0x1022_3344_5566_7788)
}

@Test func realtimePolicyWireRefusesInexactSizesAndMalformedOrdering() {
  #expect(
    parseRealtimePolicy(Array(realtimePolicyWire().dropLast()))
      == .refused(.inexactByteCount(expected: 24, actual: 23)))
  #expect(
    parseRealtimePolicy(realtimePolicyWire() + [0])
      == .refused(.inexactByteCount(expected: 24, actual: 25)))
  #expect(
    parseRealtimePolicy(realtimePolicyWire(period: 10, computation: 0, constraint: 1))
      == .refused(.policy(.zeroComputation)))
  #expect(
    parseRealtimePolicy(realtimePolicyWire(period: 10, computation: 6, constraint: 5))
      == .refused(.policy(.computationExceedsConstraint(computation: 6, constraint: 5))))
  #expect(
    parseRealtimePolicy(realtimePolicyWire(period: 10, computation: 5, constraint: 11))
      == .refused(.policy(.constraintExceedsPeriod(constraint: 11, period: 10))))
}

@Test func realtimePolicyWireWriteRefusesShortOutputBeforeByteOne() {
  guard let policy = ThreadRealtimeContract(period: 10, computation: 5, constraint: 10) else {
    Issue.record("valid realtime contract was refused")
    return
  }
  var encoded = [UInt8](repeating: 0xaa, count: ThreadRealtimePolicyWire.byteCount)
  let written = encoded.withUnsafeMutableBytes { output in
    ThreadRealtimePolicyWire.write(
      policy,
      into: UnsafeMutableRawBufferPointer(
        start: output.baseAddress, count: ThreadRealtimePolicyWire.byteCount - 1))
  }
  #expect(!written)
  #expect(encoded == [UInt8](repeating: 0xaa, count: ThreadRealtimePolicyWire.byteCount))
}

@Test func realtimePolicyScalarArgumentsRoundTripInCallOrder() {
  switch ThreadRealtimeContract.assess(period: 12, computation: 3, constraint: 8) {
  case .valid(let policy):
    var words = [UInt64](repeating: .max, count: 3)
    #expect(words.withUnsafeMutableBufferPointer { policy.writeArguments(into: $0) })
    #expect(words == [12, 3, 8])
    var short = [UInt64](repeating: .max, count: 2)
    #expect(!short.withUnsafeMutableBufferPointer { policy.writeArguments(into: $0) })
    #expect(short == [UInt64](repeating: .max, count: 2))
  case .refused(let issue):
    Issue.record("valid scalar realtime policy was refused: \(issue)")
  }

  #expect(
    ThreadRealtimeContract.assess(period: 12, computation: 0, constraint: 8)
      == .refused(.zeroComputation))
}

@Test func realtimePolicyWireValidationStaysFixedCostAtScale() {
  let wire = realtimePolicyWire(
    period: UInt64.max, computation: 1, constraint: UInt64.max)
  var accepted = 0
  for _ in 0..<4_096 {
    if case .valid(let policy) = parseRealtimePolicy(wire) {
      accepted += policy.reservationPpb == 1 ? 1 : 0
    }
  }
  #expect(accepted == 4_096)
}
