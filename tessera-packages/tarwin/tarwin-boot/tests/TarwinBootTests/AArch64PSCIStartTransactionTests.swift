import TarwinBoot
import Testing

private func psciRequest(_ hardwareID: UInt64, index: Int = 1) -> CPUStartupRequest {
  CPUStartupRequest(inventoryIndex: index, hardwareID: hardwareID, acpiUID: nil)
}

@Test func argumentsRequireAnEncodableMPIDR() {
  // Bits outside the affinity levels cannot be encoded in the SMC64 form.
  #expect(
    AArch64PSCIStartTransaction.arguments(
      for: psciRequest(1 << 40), entryPoint: 0x8000, contextID: 0)
      == .failure(.targetHardwareIDNotMPIDR(hardwareID: 1 << 40)))
  // Affinity level three and the low levels do encode.
  #expect(
    AArch64PSCIStartTransaction.arguments(
      for: psciRequest(0x81_0000_0102), entryPoint: 0x8000, contextID: 0)
      != .failure(.targetHardwareIDNotMPIDR(hardwareID: 0x81_0000_0102)))
}

@Test func argumentsRequireAnAlignedNonzeroEntryPoint() {
  for address in [UInt64(0), 0x8001, 0x8002, 0x8003] {
    #expect(
      AArch64PSCIStartTransaction.arguments(
        for: psciRequest(1), entryPoint: address, contextID: 0)
        == .failure(.malformedEntryPoint(address: address)))
  }
  #expect(
    AArch64PSCIStartTransaction.arguments(for: psciRequest(1), entryPoint: 0x8004, contextID: 0)
      != .failure(.malformedEntryPoint(address: 0x8004)))
}

@Test func constructedArgumentsAreTheExactDoorbellEncoding() throws {
  let arguments = try #require(
    try? AArch64PSCIStartTransaction.arguments(
      for: psciRequest(0x102), entryPoint: 0x40_0000, contextID: 0xdead_beef).get())
  #expect(
    arguments.functionID == 0xC400_0003 && arguments.targetMPIDR == 0x102
      && arguments.entryPoint == 0x40_0000 && arguments.contextID == 0xdead_beef)
}

@Test func startIssuesExactlyOneMonitorCallInArgumentOrder() throws {
  var calls: [(UInt64, UInt64, UInt64, UInt64)] = []
  let result = AArch64PSCIStartTransaction.start(
    request: psciRequest(7), entryPoint: 0x80_0000, contextID: 0x1111
  ) { x0, x1, x2, x3 in
    calls.append((x0, x1, x2, x3))
    return 0
  }
  let call = try #require(calls.first)
  #expect(calls.count == 1)
  #expect(call.0 == 0xC400_0003 && call.1 == 7 && call.2 == 0x80_0000 && call.3 == 0x1111)
  #expect((try? result.get()) != nil)
}

@Test func validationFailureIssuesNoMonitorCall() {
  var calls = 0
  let result = AArch64PSCIStartTransaction.start(
    request: psciRequest(1), entryPoint: 0, contextID: 0
  ) { _, _, _, _ in calls += 1; return 0 }
  #expect(result == .failure(.malformedEntryPoint(address: 0)) && calls == 0)
}

@Test func everyFirmwareRefusalIsExactEvidence() {
  let cases: [(UInt64, AArch64PSCIReturn)] = [
    (UInt64(bitPattern: -1), .notSupported),
    (UInt64(bitPattern: -2), .invalidParameters),
    (UInt64(bitPattern: -3), .denied),
    (UInt64(bitPattern: -4), .alreadyOn),
    (UInt64(bitPattern: -5), .onPending),
    (UInt64(bitPattern: -6), .internalFailure),
    (UInt64(bitPattern: -7), .notPresent),
    (UInt64(bitPattern: -8), .disabled),
    (UInt64(bitPattern: -9), .invalidAddress),
    (UInt64(bitPattern: -10), .unrecognized(rawValue: UInt64(bitPattern: -10))),
    (1, .unrecognized(rawValue: 1)),
  ]
  for (word, expected) in cases {
    let result = AArch64PSCIStartTransaction.start(
      request: psciRequest(1), entryPoint: 0x8000, contextID: 0
    ) { _, _, _, _ in word }
    #expect(result == .failure(.firmwareRefusal(expected)))
  }
}
