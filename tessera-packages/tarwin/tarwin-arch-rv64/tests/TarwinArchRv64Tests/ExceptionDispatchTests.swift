import TarwinArchRv64
import Testing

private func dispatchFaults() -> RvExpectedUserCopyFaults {
  RvExpectedUserCopyFaults(
    load8Access: 0x1000, load8Fixup: 0x1010,
    store8Access: 0x1020, store8Fixup: 0x1030,
    copyinHeadAccess: 0x2000, copyinChunkAccess: 0x2010,
    copyinTailAccess: 0x2020, copyinByteAccess: 0x2030,
    copyinFixup: 0x2040,
    copyoutHeadAccess: 0x3000, copyoutChunkAccess: 0x3010,
    copyoutTailAccess: 0x3020, copyoutByteAccess: 0x3030,
    copyoutFixup: 0x3040)
}

private func dispatch(
  _ cause: RvTrapCause,
  value: UInt64 = 0,
  pc: UInt64 = 0,
  user: Bool = true,
  faults: RvExpectedUserCopyFaults = dispatchFaults()
) -> RvExceptionDisposition {
  rvExceptionDisposition(
    cause: cause, trapValue: value, exceptionPC: pc,
    fromUser: user, copyFaults: faults)
}

@Test func rvExceptionDispatchSeparatesSyscallsInterruptsAndMachineChecks() {
  #expect(dispatch(.environmentCallFromU) == .systemCall)
  #expect(dispatch(.environmentCallFromU, user: false) == .kernelPanic)
  #expect(dispatch(.supervisorTimerInterrupt) == .interrupt)
  #expect(dispatch(.supervisorExternalInterrupt, user: false) == .interrupt)
  #expect(dispatch(.machineSoftwareInterrupt) == .interrupt)
  #expect(dispatch(.hardwareError) == .machineCheck)
  #expect(dispatch(.hardwareError, user: false) == .machineCheck)
}

@Test func rvExceptionDispatchMapsUserFaultsAndCFITypes() {
  #expect(dispatch(.instructionPageFault) == .userFault(.instructionAbort))
  #expect(dispatch(.loadPageFault) == .userFault(.dataAbort))
  #expect(dispatch(.storePageFault) == .userFault(.dataAbort))
  #expect(dispatch(.instructionAccessFault) == .userFault(.memoryAccess))
  #expect(dispatch(.loadAccessFault) == .userFault(.memoryAccess))
  #expect(dispatch(.storeAccessFault) == .userFault(.memoryAccess))
  #expect(dispatch(.instructionAddressMisaligned) == .userFault(.alignment))
  #expect(dispatch(.loadAddressMisaligned) == .userFault(.alignment))
  #expect(dispatch(.storeAddressMisaligned) == .userFault(.alignment))
  #expect(dispatch(.illegalInstruction) == .userFault(.undefinedInstruction))
  #expect(dispatch(.breakpoint) == .userFault(.debug))
  #expect(dispatch(.softwareCheck, value: 2) == .userFault(.controlFlow))
  #expect(dispatch(.softwareCheck, value: 3) == .userFault(.shadowStack))
  #expect(dispatch(.softwareCheck, value: 9) == .userFault(.unknown))
  #expect(dispatch(.exception(20)) == .userFault(.unknown))
  #expect(dispatch(.environmentCallFromS) == .kernelPanic)
  #expect(dispatch(.environmentCallFromVS) == .kernelPanic)
}

@Test func rvExceptionDispatchRecoversOnlyExactKernelUserCopyAccessFaults() {
  #expect(dispatch(.loadPageFault, pc: 0x2000, user: false) == .copyFixup(0x2040))
  #expect(dispatch(.storePageFault, pc: 0x3010, user: false) == .copyFixup(0x3040))
  #expect(dispatch(.loadPageFault, pc: 0x2030, user: false) == .copyFixup(0x2040))
  #expect(dispatch(.storePageFault, pc: 0x3030, user: false) == .copyFixup(0x3040))
  #expect(dispatch(.loadPageFault, pc: 0x2004, user: false) == .kernelPanic)
  #expect(dispatch(.instructionPageFault, pc: 0x2000, user: false) == .kernelPanic)
  #expect(dispatch(.loadAccessFault, pc: 0x2000, user: false) == .kernelPanic)
  #expect(
    dispatch(.loadPageFault, pc: 0x2000, user: false, faults: .empty) == .kernelPanic)

  // The same exact address in a user frame is not kernel-copy evidence.
  #expect(dispatch(.loadPageFault, pc: 0x2000, user: true) == .userFault(.dataAbort))
}
