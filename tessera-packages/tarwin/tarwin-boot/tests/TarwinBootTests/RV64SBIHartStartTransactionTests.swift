import TarwinBoot
import Testing

private func hsmRequest(_ hardwareID: UInt64, index: Int = 1) -> CPUStartupRequest {
  CPUStartupRequest(inventoryIndex: index, hardwareID: hardwareID, acpiUID: nil)
}

@Test func rv64ArgumentsRequireAnEncodableHartID() {
  #expect(
    RV64SBIHartStartTransaction.arguments(
      for: hsmRequest(.max), entryPoint: 0x8020_0000, contextID: 0)
      == .failure(.targetHardwareIDNotHartID(hardwareID: .max)))
}

@Test func rv64ArgumentsRequireAValidPhysicalEntryPoint() {
  for address in [UInt64(0), 0x8020_0001, 0x8020_0002, 0x8020_0003, UInt64(1) << 56] {
    #expect(
      RV64SBIHartStartTransaction.arguments(
        for: hsmRequest(3), entryPoint: address, contextID: 0)
        == .failure(.malformedEntryPoint(address: address)))
  }
}

@Test func rv64ConstructedArgumentsAreTheExactDoorbellEncoding() throws {
  let arguments = try #require(
    try? RV64SBIHartStartTransaction.arguments(
      for: hsmRequest(7), entryPoint: 0x8020_0000, contextID: 0xdead_beef).get())
  #expect(
    arguments.extensionID == 0x48_534d && arguments.functionID == 0
      && arguments.targetHartID == 7 && arguments.entryPoint == 0x8020_0000
      && arguments.contextID == 0xdead_beef)
}

@Test func rv64StartIssuesExactlyOneECALLInRegisterOrder() throws {
  var calls: [(UInt64, UInt64, UInt64, UInt64, UInt64)] = []
  let result = RV64SBIHartStartTransaction.start(
    request: hsmRequest(7), entryPoint: 0x8020_0000, contextID: 0x1111
  ) { a0, a1, a2, a6, a7 in
    calls.append((a0, a1, a2, a6, a7))
    return 0
  }
  let call = try #require(calls.first)
  #expect(calls.count == 1)
  #expect(call.0 == 7 && call.1 == 0x8020_0000 && call.2 == 0x1111 && call.3 == 0
    && call.4 == 0x48_534d)
  #expect((try? result.get()) != nil)
}

@Test func rv64ValidationFailureIssuesNoECALL() {
  var calls = 0
  let result = RV64SBIHartStartTransaction.start(
    request: hsmRequest(1), entryPoint: 0, contextID: 0
  ) { _, _, _, _, _ in calls += 1; return 0 }
  #expect(result == .failure(.malformedEntryPoint(address: 0)) && calls == 0)
}

@Test func rv64EveryFirmwareRefusalIsExactEvidence() {
  let cases: [(UInt64, RV64SBIReturn)] = [
    (UInt64(bitPattern: -1), .failed),
    (UInt64(bitPattern: -2), .notSupported),
    (UInt64(bitPattern: -3), .invalidParameters),
    (UInt64(bitPattern: -4), .denied),
    (UInt64(bitPattern: -5), .invalidAddress),
    (UInt64(bitPattern: -6), .alreadyAvailable),
    (UInt64(bitPattern: -7), .alreadyStarted),
    (UInt64(bitPattern: -8), .alreadyStopped),
    (UInt64(bitPattern: -9), .noSharedMemory),
    (UInt64(bitPattern: -10), .unrecognized(rawValue: UInt64(bitPattern: -10))),
    (1, .unrecognized(rawValue: 1)),
  ]
  for (word, expected) in cases {
    let result = RV64SBIHartStartTransaction.start(
      request: hsmRequest(1), entryPoint: 0x8020_0000, contextID: 0
    ) { _, _, _, _, _ in word }
    #expect(result == .failure(.firmwareRefusal(expected)))
  }
}
