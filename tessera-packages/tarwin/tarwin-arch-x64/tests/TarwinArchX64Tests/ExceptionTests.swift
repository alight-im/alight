import TarwinArchX64
import Testing

@Test func x64ExceptionVectorsAndPageFaultErrorDecodeExactly() {
  #expect(X64ExceptionVector.pageFault.rawValue == 14)
  #expect(X64ExceptionVector.controlProtection.rawValue == 21)
  #expect(X64ExceptionVector.security.rawValue == 30)

  let nonPresentWrite = X64PageFaultError(rawValue: 6)
  #expect(!nonPresentWrite.protectionViolation)
  #expect(nonPresentWrite.write)
  #expect(nonPresentWrite.userAccess)
  #expect(!nonPresentWrite.instructionFetch)
  #expect(nonPresentWrite.isOrdinaryTranslationFault)

  let presentExecute = X64PageFaultError(rawValue: 0x15)
  #expect(presentExecute.protectionViolation)
  #expect(presentExecute.userAccess)
  #expect(presentExecute.instructionFetch)
  #expect(!presentExecute.isOrdinaryTranslationFault)

  let shadow = X64PageFaultError(rawValue: 0x45)
  #expect(shadow.shadowStackAccess)
  #expect(!shadow.isOrdinaryTranslationFault)
  let sgx = X64PageFaultError(rawValue: 1 << 15)
  #expect(sgx.softwareGuardExtension)
  #expect(!sgx.isOrdinaryTranslationFault)
  #expect(X64PageFaultError(rawValue: 0x80).hasReservedOrNewBits)
  #expect(X64PageFaultError(rawValue: 0x100).hasReservedOrNewBits)
  #expect(!X64PageFaultError(rawValue: 0x100).isOrdinaryTranslationFault)

  #expect(X64ControlProtectionError.nearReturn.causeClass == 1)
  #expect(X64ControlProtectionError.farReturnOrIRET.causeClass == 2)
  #expect(X64ControlProtectionError.missingEndbranch.isForwardEdgeViolation)
  #expect(X64ControlProtectionError.restoreSSP.isBackwardEdgeViolation)
  #expect(!X64ControlProtectionError.setSSBSY.isForwardEdgeViolation)
  let enclaveEndbranch = X64ControlProtectionError(rawValue: (1 << 15) | 3)
  #expect(enclaveEndbranch.inEnclave)
  #expect(enclaveEndbranch.isForwardEdgeViolation)
  #expect(!enclaveEndbranch.hasReservedOrNewBits)
  #expect(X64ControlProtectionError(rawValue: 0).hasReservedOrNewBits)
  #expect(X64ControlProtectionError(rawValue: 6).hasReservedOrNewBits)
  #expect(X64ControlProtectionError(rawValue: 1 << 16).hasReservedOrNewBits)
}

@Test func x64TrapFrameExposesPageFaultClassification() {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard let frame = X64TrapFrame(bytes: storage) else {
    Issue.record("frame init")
    return
  }
  storage.baseAddress!.storeBytes(of: UInt64(14), toByteOffset: X64TrapLayout.vector, as: UInt64.self)
  storage.baseAddress!.storeBytes(of: UInt64(6), toByteOffset: X64TrapLayout.error, as: UInt64.self)
  #expect(frame.exceptionVector == .pageFault)
  #expect(frame.pageFaultError?.write == true)
  #expect(frame.pageFaultError?.userAccess == true)
  storage.baseAddress!.storeBytes(of: UInt64(13), toByteOffset: X64TrapLayout.vector, as: UInt64.self)
  #expect(frame.exceptionVector == .generalProtection)
  #expect(frame.pageFaultError == nil)
  storage.baseAddress!.storeBytes(of: UInt64(21), toByteOffset: X64TrapLayout.vector, as: UInt64.self)
  storage.baseAddress!.storeBytes(of: UInt64(3), toByteOffset: X64TrapLayout.error, as: UInt64.self)
  #expect(frame.exceptionVector == .controlProtection)
  #expect(frame.controlProtectionError == .missingEndbranch)
  #expect(frame.controlProtectionError?.isForwardEdgeViolation == true)
}
