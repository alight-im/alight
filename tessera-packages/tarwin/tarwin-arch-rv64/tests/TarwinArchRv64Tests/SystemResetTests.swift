import TarwinArchRv64
import Testing

@Test func rvSystemResetOperandsAreTheArchitecturalZeroExtendedWords() {
  let shutdown = rvSystemResetOperands(type: .shutdown, reason: .none)
  #expect(shutdown.type == 0)
  #expect(shutdown.reason == 0)

  let coldFailure = rvSystemResetOperands(type: .coldReboot, reason: .systemFailure)
  #expect(coldFailure.type == 1)
  #expect(coldFailure.reason == 1)

  let warm = rvSystemResetOperands(type: .warmReboot, reason: .none)
  #expect(warm.type == 2)
  #expect(warm.reason == 0)
}

@Test func rvSystemResetReturnWordsDecodeOnlyTheSbiContract() {
  #expect(rvDecodeSystemReset(error: UInt64(bitPattern: Int64(-1))) == .failure(.failed))
  #expect(rvDecodeSystemReset(error: UInt64(bitPattern: Int64(-2))) == .failure(.notSupported))
  #expect(rvDecodeSystemReset(error: UInt64(bitPattern: Int64(-3))) == .failure(.invalidParameter))

  // Zero is not a reportable outcome: an accepted terminal transition does
  // not return. Other positive or negative words are outside SRST's contract.
  #expect(rvDecodeSystemReset(error: 0) == .malformed)
  #expect(rvDecodeSystemReset(error: 1) == .malformed)
  #expect(rvDecodeSystemReset(error: UInt64(bitPattern: Int64(-4))) == .malformed)
}
