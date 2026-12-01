import TarwinArchAarch64
import Testing

@Test func exceptionSyndromeDecodesArchitectedFields() {
  let svc = ArmExceptionSyndrome(rawValue: (UInt64(0x15) << 26) | (1 << 25) | 0x1234)
  #expect(svc.exceptionClass == .svc64)
  #expect(svc.instructionLength32)
  #expect(svc.immediate16 == 0x1234)
  #expect(svc.syndrome == 0x1234)
  #expect(svc.isSupervisorCall)
  #expect(!svc.isDataAbort)
  #expect(!svc.hasReservedBits)

  let withISS2 = ArmExceptionSyndrome(rawValue: svc.rawValue | (UInt64(0x13) << 32))
  #expect(withISS2.syndrome2 == 0x13)
  #expect(!withISS2.hasReservedBits)
  #expect(ArmExceptionSyndrome(rawValue: UInt64(1) << 56).hasReservedBits)

  let dataISS: UInt64 = (1 << 24) | (3 << 22) | (1 << 21) | (17 << 16)
    | (1 << 15) | (1 << 14) | (1 << 10) | (1 << 9) | (1 << 8) | (1 << 7)
    | (1 << 6) | 0x0f
  let data = ArmExceptionSyndrome(rawValue: (UInt64(0x24) << 26) | dataISS)
  #expect(data.exceptionClass == .dataAbortLower)
  #expect(data.isDataAbort)
  let abort = data.dataAbort
  #expect(abort?.instructionSyndromeValid == true)
  #expect(abort?.accessWidth == .doubleword)
  #expect(abort?.signExtended == true)
  #expect(abort?.syndromeRegister == 17)
  #expect(abort?.sixtyFourBitRegister == true)
  #expect(abort?.acquireRelease == true)
  #expect(abort?.faultNotValid == true)
  #expect(abort?.externalAbort == true)
  #expect(abort?.cacheMaintenance == true)
  #expect(abort?.stageOneTranslationTableWalk == true)
  #expect(abort?.write == true)
  #expect(abort?.faultStatus.rawValue == 0x0f)
  #expect(abort?.faultStatus.translationTableLevel == 3)
  #expect(abort?.faultStatus.isPermissionFault == true)

  let invalidISS = ArmDataAbortSyndrome(syndrome: 0x04)
  #expect(invalidISS.accessWidth == nil)
  #expect(!invalidISS.write)
  #expect(invalidISS.faultStatus.isTranslationFault)
  #expect(invalidISS.faultStatus.translationTableLevel == 0)

  #expect(ArmFaultStatus(rawValue: 0x11).isSynchronousTagCheckFault)
  #expect(ArmFaultStatus(rawValue: 0x30).isTLBConflictAbort)
  #expect(ArmFaultStatus(rawValue: 0x35).isUnsupportedAtomicUpdate)
  #expect(ArmFaultStatus(rawValue: 0x20).translationTableLevel == nil)
  #expect(ArmFaultStatus(rawValue: 0xc4).rawValue == 0xc4)
  #expect(ArmFaultStatus(rawValue: 0xc4).translationTableLevel == nil)

  #expect(ArmExceptionClass.pointerAuthentication.rawValue == 0x09)
  #expect(ArmExceptionClass.branchTarget.rawValue == 0x0d)
  #expect(ArmExceptionClass.eretTrap.rawValue == 0x1a)
  #expect(ArmExceptionClass.floatingPointPointerAuthentication.rawValue == 0x1c)
  #expect(ArmExceptionClass.smeAccess.rawValue == 0x1d)
  #expect(ArmExceptionClass.mopsException.rawValue == 0x27)
  #expect(ArmExceptionClass.guardedControlStack.rawValue == 0x2d)

  let gcsISS2: UInt64 = (1 << 8) | (1 << 9) | (1 << 6) | (1 << 5) | 31
  let gcsAbort = ArmExceptionSyndrome(
    rawValue: (UInt64(0x24) << 26) | (gcsISS2 << 32) | (1 << 24) | 0x0f)
  #expect(gcsAbort.dataAbort?.guardedControlStackAccess == true)
  #expect(gcsAbort.dataAbort?.tagAccess == true)
  #expect(gcsAbort.dataAbort?.overlay == true)
  #expect(gcsAbort.dataAbort?.dirtyBit == true)
  #expect(gcsAbort.dataAbort?.extendedSyndromeRegister == 31)
  #expect(gcsAbort.dataAbort?.hasOutOfRangeBits == false)
  #expect(ArmDataAbortSyndrome(syndrome: 1 << 25).hasOutOfRangeBits)
  #expect(ArmDataAbortSyndrome(syndrome: 0, syndrome2: 1 << 24).hasOutOfRangeBits)
}
