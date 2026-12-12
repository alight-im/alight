import TarwinArchX64
import Testing

@Test func x64SVMTLBControlOperationsAreExactEncodings() {
  #expect(X64SVMTLBControlOperation.none.rawValue == 0)
  #expect(X64SVMTLBControlOperation.allASIDs.rawValue == 1)
  #expect(X64SVMTLBControlOperation.currentASID.rawValue == 3)
  #expect(X64SVMTLBControlOperation.currentASIDNonGlobal.rawValue == 7)
  for value in UInt8(0)...UInt8(8) {
    let expected: X64SVMTLBControlOperation? =
      switch value {
      case 0: X64SVMTLBControlOperation.none
      case 1: .allASIDs
      case 3: .currentASID
      case 7: .currentASIDNonGlobal
      default: nil
      }
    #expect(x64SVMTLBControlOperation(value) == expected)
  }
}

@Test func x64SVMTLBFlushEvidenceIsTheArchitecturalCPUIDBit() {
  #expect(X64SVMTLBFlushCapabilities.flushByASIDBit == UInt64(1) << 6)
  #expect(!X64SVMTLBFlushCapabilities(featuresEDX: ~(UInt64(1) << 6)).flushByASID)
  #expect(X64SVMTLBFlushCapabilities(featuresEDX: UInt64(1) << 6).flushByASID)
}

@Test func x64SVMTLBFlushAdmissionBroadensOnlyWithoutSelectiveEvidence() {
  let selective = X64SVMTLBFlushCapabilities(featuresEDX: UInt64(1) << 6)
  #expect(x64SVMTLBFlush(.currentASID, capabilities: selective) == .currentASID)
  #expect(
    x64SVMTLBFlush(.currentASIDNonGlobal, capabilities: selective)
      == .currentASIDNonGlobal)
  #expect(x64SVMTLBFlush(.allASIDs, capabilities: selective) == .allASIDs)

  let broadOnly = X64SVMTLBFlushCapabilities(featuresEDX: 0)
  for request in [X64SVMTLBFlushRequest.currentASID, .currentASIDNonGlobal] {
    let admitted = x64SVMTLBFlush(request, capabilities: broadOnly)
    #expect(admitted == .fallbackAllASIDs)
    #expect(admitted.operation == .allASIDs)
    #expect(admitted.control == 1)
  }
  #expect(x64SVMTLBFlush(.allASIDs, capabilities: broadOnly).control == 1)
  #expect(x64SVMTLBFlush(.currentASID, capabilities: selective).control == 3)
  #expect(x64SVMTLBFlush(.currentASIDNonGlobal, capabilities: selective).control == 7)
}

@Test func x64SVMTLBControlJoinKeepsTheBroadestObligation() {
  for operation in [
    X64SVMTLBControlOperation.none, .allASIDs, .currentASID, .currentASIDNonGlobal,
  ] {
    #expect(x64SVMTLBControlJoin(.none, operation) == operation)
    #expect(x64SVMTLBControlJoin(operation, .none) == operation)
    #expect(x64SVMTLBControlJoin(.allASIDs, operation) == .allASIDs)
    #expect(x64SVMTLBControlJoin(operation, .allASIDs) == .allASIDs)
  }
  #expect(x64SVMTLBControlJoin(.currentASID, .currentASIDNonGlobal) == .currentASID)
  #expect(x64SVMTLBControlJoin(.currentASIDNonGlobal, .currentASID) == .currentASID)
  #expect(
    x64SVMTLBControlJoin(.currentASIDNonGlobal, .currentASIDNonGlobal)
      == .currentASIDNonGlobal)

  #expect(x64SVMTLBControlJoin(UInt8(0), UInt8(7)) == 7)
  #expect(x64SVMTLBControlJoin(UInt8(1), UInt8(7)) == 1)
  #expect(x64SVMTLBControlJoin(UInt8(3), UInt8(7)) == 3)
  for malformed in [UInt8(2), 4, 5, 6, 8, 0xff] {
    #expect(x64SVMTLBControlJoin(malformed, 1) == nil)
    #expect(x64SVMTLBControlJoin(1, malformed) == nil)
  }
}
