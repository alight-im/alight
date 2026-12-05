import TarwinBoot
import Testing

private func hsmProbeFailure(
  _ result: Result<Void, RV64SBIHSMProbeFailure>
) -> RV64SBIHSMProbeFailure? {
  if case .failure(let failure) = result { return failure }
  return nil
}

@Test func hsmProbeIssuesExactlyOneECALLInRegisterOrder() throws {
  var calls: [(UInt64, UInt64, UInt64)] = []
  let result = RV64SBIHSMProbe.probeHSM { a0, a6, a7 in
    calls.append((a0, a6, a7))
    return (error: 0, value: 1)
  }
  let call = try #require(calls.first)
  #expect(calls.count == 1)
  #expect(call.0 == 0x48_534d && call.1 == 3 && call.2 == 0x10)
  #expect((try? result.get()) != nil)
}

@Test func hsmProbeAcceptsAnyNonzeroPresenceValue() {
  for value in [UInt64(1), 0xffff_ffff, .max] {
    let result = RV64SBIHSMProbe.probeHSM { _, _, _ in (error: 0, value: value) }
    #expect((try? result.get()) != nil)
  }
}

@Test func hsmProbeReportsExactAbsenceEvidence() {
  var calls = 0
  let result = RV64SBIHSMProbe.probeHSM { _, _, _ in
    calls += 1
    return (error: 0, value: 0)
  }
  #expect(hsmProbeFailure(result) == .hsmExtensionAbsent && calls == 1)
}

@Test func hsmProbeReportsEveryRefusalAsExactEvidence() {
  let cases: [(UInt64, RV64SBIReturn)] = [
    (UInt64(bitPattern: -1), .failed),
    (UInt64(bitPattern: -2), .notSupported),
    (UInt64(bitPattern: -3), .invalidParameters),
    (UInt64(bitPattern: -10), .unrecognized(rawValue: UInt64(bitPattern: -10))),
    (1, .unrecognized(rawValue: 1)),
  ]
  for (word, expected) in cases {
    let result = RV64SBIHSMProbe.probeHSM { _, _, _ in (error: word, value: 1) }
    #expect(hsmProbeFailure(result) == .probeRefusal(expected))
  }
}

@Test func hsmProbeIgnoresTheValueWordWhenTheProbeIsRefused() {
  let result = RV64SBIHSMProbe.probeHSM { _, _, _ in
    (error: UInt64(bitPattern: -2), value: 1)
  }
  #expect(hsmProbeFailure(result) == .probeRefusal(.notSupported))
}
