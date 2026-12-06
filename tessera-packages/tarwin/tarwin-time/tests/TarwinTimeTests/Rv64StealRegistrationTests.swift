import TarwinTime
import Testing

@Suite struct Rv64StealRegistrationTests {
  private let stealHost = ParavirtualHypervisor(
    tarwin: true, clock: true, stealTime: true, kick: false, yield: false,
    featureBase: 0)

  /// Independent host-side STA decoding. A successful placement is the one
  /// the host would bind; malformed operands receive the contract's refusals
  /// rather than reaching memory registration.
  private func hostDecodes(
    _ a7: UInt64, _ a6: UInt64, _ a0: UInt64, _ a1: UInt64, _ a2: UInt64,
    physicalBits: UInt8
  ) -> (registered: UInt64?, error: UInt64) {
    let notSupported = UInt64(bitPattern: -2)
    let invalidParameter = UInt64(bitPattern: -3)
    guard a7 == ParavirtualGuestABI.sbiStealTime else { return (nil, notSupported) }
    guard a6 == 0 else { return (nil, notSupported) }
    guard a2 == 0 else { return (nil, invalidParameter) }
    if a0 == .max && a1 == .max { return (nil, 0) }
    guard a1 == 0, a0 & 63 == 0, physicalBits < 64, a0 >> UInt64(physicalBits) == 0,
      a0 <= UInt64.max - UInt64(ParavirtualStealTime.recordSize - 1),
      (a0 + UInt64(ParavirtualStealTime.recordSize - 1)) >> UInt64(physicalBits) == 0
    else {
      return (nil, invalidParameter)
    }
    return (a0, 0)
  }

  @Test func registrationOperandsBindExactlyOneValidRecordThroughTheHostContract() throws {
    let call = try #require(
      Rv64StealTimeRegistration.encoding(
        address: 0x8000_1000, physicalBits: 41, hypervisor: stealHost))
    let decoded = hostDecodes(call.a7, call.a6, call.a0, call.a1, call.a2, physicalBits: 41)
    #expect(decoded.registered == 0x8000_1000)
    #expect(decoded.error == 0)
    #expect(call.a7 == ParavirtualGuestABI.sbiStealTime)
    #expect(call.a6 == 0 && call.a1 == 0 && call.a2 == 0)
  }

  @Test func invalidPlacementOrMissingEvidenceNeverInvokesEcall() {
    var invocations = 0
    let outcome = Rv64StealTimeRegistration.invoke(
      address: 0x8000_1008, physicalBits: 41, hypervisor: stealHost
    ) { _, _, _, _, _ in
      invocations += 1
      return (0, 0)
    }
    #expect(outcome == .invalidPlacement)
    #expect(invocations == 0)

    let noSteal = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
      featureBase: 0)
    let unavailable = Rv64StealTimeRegistration.invoke(
      address: 0x8000_1000, physicalBits: 41, hypervisor: noSteal
    ) { _, _, _, _, _ in
      invocations += 1
      return (0, 0)
    }
    #expect(unavailable == .unavailable)
    #expect(invocations == 0)

    // A base address inside the implemented width is not enough when the
    // record's storage extent leaves it. At five bits no 64-byte record can
    // exist; at six bits address zero is exactly the whole valid extent.
    let narrow = Rv64StealTimeRegistration.invoke(
      address: 0, physicalBits: 5, hypervisor: stealHost
    ) { _, _, _, _, _ in
      invocations += 1
      return (0, 0)
    }
    #expect(narrow == .invalidPlacement)
    #expect(invocations == 0)
    #expect(
      Rv64StealTimeRegistration.encoding(address: 0, physicalBits: 6, hypervisor: stealHost) != nil)
  }

  @Test func invocationPreservesSBICompletionEvidence() {
    var operands: (UInt64, UInt64, UInt64, UInt64, UInt64)?
    let invalid = UInt64(bitPattern: -3)
    let refused = Rv64StealTimeRegistration.invoke(
      address: 0x8000_1000, physicalBits: 41, hypervisor: stealHost
    ) { a7, a6, a0, a1, a2 in
      operands = (a7, a6, a0, a1, a2)
      let decoded = hostDecodes(a7, a6, a0, a1, a2, physicalBits: 41)
      return (decoded.error == 0 ? invalid : decoded.error, 0)
    }
    #expect(refused == .refused(invalid))
    #expect(operands?.0 == ParavirtualGuestABI.sbiStealTime)
    #expect(operands?.2 == 0x8000_1000)

    let completed = Rv64StealTimeRegistration.invoke(
      address: 0x8000_1000, physicalBits: 41, hypervisor: stealHost
    ) { a7, a6, a0, a1, a2 in
      let decoded = hostDecodes(a7, a6, a0, a1, a2, physicalBits: 41)
      return (decoded.error, 0)
    }
    #expect(completed == .completed)
  }

  @Test func prevalidatedExecutionPreservesOnlyHostCompletionEvidence() throws {
    let call = try #require(
      Rv64StealTimeRegistration.encoding(
        address: 0x8000_1000, physicalBits: 41, hypervisor: stealHost))
    var invocations = 0
    let completed = Rv64StealTimeRegistration.invoke(call) { a7, a6, a0, a1, a2 in
      invocations += 1
      #expect((a7, a6, a0, a1, a2) == (call.a7, call.a6, call.a0, call.a1, call.a2))
      return (0, 0)
    }
    #expect(completed == .completed)
    #expect(invocations == 1)

    let denied = UInt64(bitPattern: -4)
    let refused = Rv64StealTimeRegistration.invoke(call) { _, _, _, _, _ in (denied, 0) }
    #expect(refused == .refused(denied))
  }

  @Test func disableEncodingIsTheWideAllOnesContract() {
    let disable = Rv64StealTimeRegistration.disableEncoding()
    let decoded = hostDecodes(disable.a7, disable.a6, disable.a0, disable.a1, disable.a2, physicalBits: 41)
    #expect(decoded.error == 0)
    #expect(decoded.registered == nil)
    #expect(disable.a0 == .max && disable.a1 == .max && disable.a2 == 0)
  }
}
