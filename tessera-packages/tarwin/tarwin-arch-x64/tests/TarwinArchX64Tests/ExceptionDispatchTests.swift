import TarwinArchX64
import Testing

private func dispatchFaults() -> X64ExpectedUserCopyFaults {
  X64ExpectedUserCopyFaults(
    load8Access: 0x1000, load8Fixup: 0x1010,
    store8Access: 0x1020, store8Fixup: 0x1030,
    copyinHeadAccess: 0x2000, copyinChunkAccess: 0x2010,
    copyinTailAccess: 0x2020, copyinFixup: 0x2040,
    copyoutHeadAccess: 0x3000, copyoutChunkAccess: 0x3010,
    copyoutTailAccess: 0x3020, copyoutFixup: 0x3040)
}

private func dispatch(
  _ vector: UInt64,
  error: UInt64 = 0,
  rip: UInt64 = 0,
  user: Bool = true,
  xfdError: UInt64 = 0,
  faults: X64ExpectedUserCopyFaults = dispatchFaults()
) -> X64ExceptionDisposition {
  x64ExceptionDisposition(
    vector: vector, errorCode: error, instructionPointer: rip,
    fromUser: user, xfdError: xfdError, copyFaults: faults)
}

@Test func x64ExceptionDispatchSeparatesSyscallsInterruptsAndMachineChecks() {
  #expect(dispatch(X64TrapLayout.syscallVector) == .systemCall)
  #expect(dispatch(X64TrapLayout.syscallVector, user: false) == .kernelPanic)
  #expect(dispatch(2) == .interrupt)
  #expect(dispatch(32) == .interrupt)
  #expect(dispatch(255, user: false) == .interrupt)
  #expect(dispatch(18) == .machineCheck)
  #expect(dispatch(18, user: false) == .machineCheck)
  #expect(dispatch(257) == .kernelPanic)
}

@Test func x64ExceptionDispatchMapsUserFaultsAndLazyAMXTraps() {
  #expect(dispatch(14, error: 1 << 4) == .userFault(.instructionAbort))
  #expect(dispatch(14, error: 0) == .userFault(.dataAbort))
  #expect(dispatch(14, error: 1 << 6) == .userFault(.shadowStack))
  #expect(dispatch(14, error: 1 << 3) == .userFault(.securityViolation))
  #expect(dispatch(17) == .userFault(.alignment))
  #expect(dispatch(21, error: 3) == .userFault(.controlFlow))
  for error in [UInt64(1), 2, 4, 5] {
    #expect(dispatch(21, error: error) == .userFault(.shadowStack))
  }
  #expect(dispatch(21, error: 9) == .userFault(.unknown))
  #expect(dispatch(1) == .userFault(.debug))
  #expect(dispatch(3) == .userFault(.debug))
  #expect(dispatch(6) == .userFault(.undefinedInstruction))
  #expect(dispatch(0) == .userFault(.arithmeticTrap))
  #expect(dispatch(16) == .userFault(.floatingPointAccess))
  #expect(dispatch(19) == .userFault(.floatingPointAccess))
  #expect(dispatch(20) == .userFault(.securityViolation))

  #expect(
    dispatch(7, xfdError: x64XFDAMXDataComponentMask)
      == .enableExtendedVector(.amx))
  #expect(dispatch(7) == .userFault(.floatingPointAccess))
  #expect(
    dispatch(7, xfdError: UInt64(1) << 17) == .userFault(.floatingPointAccess))
  #expect(
    dispatch(7, user: false, xfdError: x64XFDAMXDataComponentMask) == .kernelPanic)
}

@Test func x64ExceptionDispatchRecoversOnlyExactKernelUserCopyAccessFaults() {
  #expect(dispatch(14, rip: 0x2000, user: false) == .copyFixup(0x2040))
  #expect(dispatch(14, rip: 0x3010, user: false) == .copyFixup(0x3040))
  #expect(dispatch(14, rip: 0x2008, user: false) == .kernelPanic)
  #expect(dispatch(13, rip: 0x2000, user: false) == .kernelPanic)
  #expect(
    dispatch(14, rip: 0x2000, user: false, faults: .empty) == .kernelPanic)

  // The same exact address in a user frame is not kernel-copy evidence.
  #expect(dispatch(14, rip: 0x2000, user: true) == .userFault(.dataAbort))
  #expect(dispatch(8, user: true) == .kernelPanic)
}
