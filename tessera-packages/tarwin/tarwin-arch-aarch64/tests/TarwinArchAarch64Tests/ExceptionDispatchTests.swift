import TarwinArchAarch64
import Testing

private func esr(_ exceptionClass: UInt64, iss: UInt64 = 0, iss2: UInt64 = 0) -> ArmExceptionSyndrome {
  ArmExceptionSyndrome(rawValue: (exceptionClass << 26) | (iss2 << 32) | iss)
}

private func dispatchFaults() -> ArmExpectedUserCopyFaults {
  ArmExpectedUserCopyFaults(
    load8Access: 0x1000, load8Fixup: 0x1010,
    store8Access: 0x1020, store8Fixup: 0x1030,
    copyinHeadAccess: 0x2000, copyinChunkAccess: 0x2010,
    copyinTailAccess: 0x2020, copyinByteAccess: 0x2030,
    copyinFixup: 0x2040,
    copyoutHeadAccess: 0x3000, copyoutChunkAccess: 0x3010,
    copyoutTailAccess: 0x3020, copyoutByteAccess: 0x3030,
    copyoutFixup: 0x3040)
}

@Test func exceptionDispatchSeparatesSyscallsInterruptsAndMachineChecks() {
  let faults = dispatchFaults()
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x15), exceptionLink: 0, copyFaults: faults)
      == .systemCall)
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x15, iss: 1), exceptionLink: 0, copyFaults: faults)
      == .userFault(.undefinedInstruction))
  #expect(
    armExceptionDisposition(
      slot: .lowerA64IRQ, syndrome: esr(0), exceptionLink: 0, copyFaults: faults)
      == .interrupt)
  #expect(
    armExceptionDisposition(
      slot: .currentSPxFIQ, syndrome: esr(0), exceptionLink: 0, copyFaults: faults)
      == .interrupt)
  #expect(
    armExceptionDisposition(
      slot: .lowerA64SError, syndrome: esr(0x2f), exceptionLink: 0, copyFaults: faults)
      == .machineCheck)
  #expect(
    armExceptionDisposition(
      slot: .currentSP0SError, syndrome: esr(0x2f), exceptionLink: 0, copyFaults: faults)
      == .machineCheck)
}

@Test func exceptionDispatchMapsUserFaultsAndLazyExtendedVectorTraps() {
  let faults = dispatchFaults()
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x19), exceptionLink: 0, copyFaults: faults)
      == .enableExtendedVector(.sve))
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x1d), exceptionLink: 0, copyFaults: faults)
      == .enableExtendedVector(.sme))
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x20), exceptionLink: 0, copyFaults: faults)
      == .userFault(.instructionAbort))
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x24, iss: 0x04), exceptionLink: 0, copyFaults: faults)
      == .userFault(.dataAbort))
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x24, iss: 0x11), exceptionLink: 0, copyFaults: faults)
      == .userFault(.tagCheck))
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x24, iss: 0x0f, iss2: 1 << 8), exceptionLink: 0,
      copyFaults: faults) == .userFault(.shadowStack))
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x22), exceptionLink: 0, copyFaults: faults)
      == .userFault(.alignment))
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x09), exceptionLink: 0, copyFaults: faults)
      == .userFault(.controlFlow))
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x2d), exceptionLink: 0, copyFaults: faults)
      == .userFault(.shadowStack))
  #expect(
    armExceptionDisposition(
      slot: .lowerA64Sync, syndrome: esr(0x34), exceptionLink: 0, copyFaults: faults)
      == .userFault(.debug))
  #expect(
    armExceptionDisposition(
      slot: .lowerA32Sync, syndrome: esr(0x11), exceptionLink: 0, copyFaults: faults)
      == .userFault(.unsupportedAArch32))
}

@Test func exceptionDispatchRecoversOnlyExactKernelUserCopyAccessFaults() {
  let faults = dispatchFaults()
  let dataAbortCurrent = esr(0x25, iss: 0x0f)
  #expect(
    armExceptionDisposition(
      slot: .currentSPxSync, syndrome: dataAbortCurrent, exceptionLink: 0x2010,
      copyFaults: faults) == .copyFixup(0x2040))
  #expect(
    armExceptionDisposition(
      slot: .currentSP0Sync, syndrome: dataAbortCurrent, exceptionLink: 0x3010,
      copyFaults: faults) == .copyFixup(0x3040))
  #expect(
    armExceptionDisposition(
      slot: .currentSPxSync, syndrome: dataAbortCurrent, exceptionLink: 0x2018,
      copyFaults: faults) == .kernelPanic)
  #expect(
    armExceptionDisposition(
      slot: .currentSPxSync, syndrome: esr(0x21), exceptionLink: 0x2010,
      copyFaults: faults) == .kernelPanic)
  #expect(
    armExceptionDisposition(
      slot: .currentSPxSync, syndrome: dataAbortCurrent, exceptionLink: 0x2010,
      copyFaults: .empty) == .kernelPanic)
}
