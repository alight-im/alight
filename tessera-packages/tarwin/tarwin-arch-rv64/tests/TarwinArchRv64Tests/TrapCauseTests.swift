import TarwinArchRv64
import Testing

@Test func rvTrapCauseDecodesInterruptBitAndExactArchitecturalCodes() {
  #expect(RvTrapCause.environmentCallFromU.code == 8)
  #expect(!RvTrapCause.environmentCallFromU.isInterrupt)
  #expect(RvTrapCause.environmentCallFromU.isEnvironmentCallFromUser)
  #expect(RvTrapCause.instructionPageFault.isInstructionPageFault)
  #expect(RvTrapCause.loadPageFault.isLoadPageFault)
  #expect(RvTrapCause.storePageFault.isStorePageFault)
  #expect(RvTrapCause.loadPageFault.isPageFault)
  #expect(!RvTrapCause.loadAccessFault.isPageFault)
  #expect(RvTrapCause.loadAccessFault.isAccessFault)
  #expect(RvTrapCause.softwareCheck.isSoftwareCheck)
  #expect(RvTrapCause.supervisorExternalInterrupt.isInterrupt)
  #expect(RvTrapCause.supervisorExternalInterrupt.code == 9)
  #expect(RvTrapCause.localCounterOverflowInterrupt.code == 13)
  #expect(RvTrapCause(rawValue: UInt64(1) << 63 | 9) == .supervisorExternalInterrupt)

  let unknown = RvTrapCause.exception(42)
  #expect(unknown.code == 42)
  #expect(!unknown.isPageFault)
  #expect(!unknown.isSoftwareCheck)

  #expect(RvSoftwareCheckType.forwardEdgeCFI.rawValue == 2)
  #expect(RvSoftwareCheckType.backwardEdgeCFI.rawValue == 3)
  #expect(RvSoftwareCheckType.forwardEdgeCFI.isForwardEdgeCFI)
  #expect(!RvSoftwareCheckType.forwardEdgeCFI.isBackwardEdgeCFI)
  #expect(RvSoftwareCheckType.backwardEdgeCFI.isBackwardEdgeCFI)
  #expect(RvSoftwareCheckType.forwardEdgeCFI.isKnownCFIType)
  #expect(RvSoftwareCheckType.backwardEdgeCFI.isKnownCFIType)
  #expect(!RvSoftwareCheckType(rawValue: 0).isKnownCFIType)
  #expect(!RvSoftwareCheckType(rawValue: 4).isKnownCFIType)
}

@Test func rvTrapFrameExposesTypedCauseAndTrapValue() {
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  let frame = Rv64TrapFrame(base: UInt64(UInt(bitPattern: bytes.baseAddress!)))!
  bytes.baseAddress!.storeBytes(
    of: RvTrapCause.loadPageFault.rawValue, toByteOffset: Rv64TrapLayout.scause, as: UInt64.self)
  bytes.baseAddress!.storeBytes(of: UInt64(0x1234_5000), toByteOffset: Rv64TrapLayout.stval, as: UInt64.self)
  #expect(frame.cause == .loadPageFault)
  #expect(frame.cause.isPageFault)
  #expect(frame.trapValue == 0x1234_5000)
  #expect(frame.softwareCheckType == nil)
  bytes.baseAddress!.storeBytes(
    of: RvTrapCause.softwareCheck.rawValue, toByteOffset: Rv64TrapLayout.scause, as: UInt64.self)
  bytes.baseAddress!.storeBytes(of: UInt64(3), toByteOffset: Rv64TrapLayout.stval, as: UInt64.self)
  #expect(frame.softwareCheckType == .backwardEdgeCFI)
  bytes.baseAddress!.storeBytes(
    of: RvTrapCause.loadPageFault.rawValue, toByteOffset: Rv64TrapLayout.scause, as: UInt64.self)
  let pageFaultSystemCall = frame.isSystemCall
  #expect(!pageFaultSystemCall)
  bytes.baseAddress!.storeBytes(
    of: RvTrapCause.environmentCallFromU.rawValue, toByteOffset: Rv64TrapLayout.scause,
    as: UInt64.self)
  let userSystemCall = frame.isSystemCall
  #expect(userSystemCall)
}
