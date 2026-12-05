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

private func withRv64Frame(user: Bool, _ body: (inout Rv64TrapFrame) -> Void) {
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: Rv64TrapLayout.size, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  bytes.baseAddress!.storeBytes(
    of: user ? UInt64(0) : Rv64TrapLayout.sstatusSPP,
    toByteOffset: Rv64TrapLayout.sstatus, as: UInt64.self)
  guard var frame = Rv64TrapFrame(base: UInt64(UInt(bitPattern: bytes.baseAddress!))) else {
    Issue.record("missing rv64 trap frame")
    return
  }
  body(&frame)
}

@Test func rv64DebuggerFrameWritesValidateRegisterNumberAlignmentAndCanonicalHalf() {
  let kernelBase = rvKernelHalfBase(sv57: false)
  withRv64Frame(user: false) { frame in
    var outcomes: [Bool] = []
    for number in 1...31 {
      let value = number == 2 ? kernelBase + 0x9000 : UInt64(number) + 100
      outcomes.append(frame.setDebuggerRegister(number, value, sv57: false))
    }
    outcomes.append(frame.setDebuggerRegister(0, 1, sv57: false))
    outcomes.append(frame.setDebuggerRegister(32, 1, sv57: false))
    let ra = frame.loadWord(Rv64TrapLayout.ra)
    let sp = frame.loadWord(Rv64TrapLayout.sp)
    let t6 = frame.loadWord(Rv64TrapLayout.t6)
    #expect(outcomes == [Bool](repeating: true, count: 31) + [false, false])
    #expect(ra == 101)
    #expect(sp == kernelBase + 0x9000)
    #expect(t6 == 131)

    outcomes = [
      frame.setDebuggerStackPointer(kernelBase + 0x9010, sv57: false),
      frame.setDebuggerStackPointer(kernelBase + 0x9018, sv57: false),
      frame.setDebuggerStackPointer(0x1_0000_0000, sv57: false),
      frame.setDebuggerProgramCounter(kernelBase + 0x1002, sv57: false),
      frame.setDebuggerProgramCounter(kernelBase + 0x1001, sv57: false),
      frame.setDebuggerProgramCounter(0x1_0000_0000, sv57: false),
    ]
    let pc = frame.loadWord(Rv64TrapLayout.sepc)
    #expect(outcomes == [true, false, false, true, false, false])
    #expect(pc == kernelBase + 0x1002)
  }

  withRv64Frame(user: true) { frame in
    let outcomes = [
      frame.setDebuggerStackPointer(0x1_0000_1000, sv57: false),
      frame.setDebuggerStackPointer(0x1_0000_1008, sv57: false),
      frame.setDebuggerStackPointer(rvKernelHalfBase(sv57: false), sv57: false),
      frame.setDebuggerProgramCounter(0x1_0000_2002, sv57: false),
      frame.setDebuggerProgramCounter(rvKernelHalfBase(sv57: false), sv57: false),
    ]
    #expect(outcomes == [true, false, false, true, false])
  }
}

@Test func rv64DebuggerFrameWritesFollowTheSelectedCanonicalBoundary() {
  let sv57Only: UInt64 = 0xff00_0000_0000_2000
  #expect(rvCanonicalUserAddress(0x1_0000_0000, sv57: false))
  #expect(!rvCanonicalUserAddress(0x8000, sv57: false))
  #expect(!rvCanonicalUserAddress(UInt64(1) << 47, sv57: false))
  #expect(rvCanonicalUserAddress(UInt64(1) << 47, sv57: true))
  withRv64Frame(user: false) { frame in
    let outcomes = [
      frame.setDebuggerProgramCounter(sv57Only, sv57: true),
      frame.setDebuggerProgramCounter(sv57Only, sv57: false),
      frame.setDebuggerStackPointer(sv57Only, sv57: true),
      frame.setDebuggerStackPointer(sv57Only, sv57: false),
    ]
    #expect(outcomes == [true, false, true, false])
  }
}

@Test func rv64UserShadowStackPointerIsTypedValidatedFrameState() {
  withRv64Frame(user: true) { frame in
    let valid: UInt64 = 0x1_0001_0000
    let outcomes = [
      frame.userShadowStackPointer == 0,
      frame.setUserShadowStackPointer(valid, sv57: false),
      frame.userShadowStackPointer == valid,
      frame.setUserShadowStackPointer(0, sv57: false),
      frame.setUserShadowStackPointer(valid + 4, sv57: false),
      frame.setUserShadowStackPointer(0x8000, sv57: false),
      frame.setUserShadowStackPointer(rvKernelHalfBase(sv57: false), sv57: false),
      frame.userShadowStackPointer == valid,
    ]
    #expect(outcomes == [true, true, true, false, false, false, false, true])
  }

  withRv64Frame(user: false) { frame in
    let outcome = (
      frame.userShadowStackPointer == nil,
      frame.setUserShadowStackPointer(0x1_0001_0000, sv57: false),
      frame.validUserShadowStack(sv57: false))
    #expect(outcome == (true, false, false))
  }
}

@Test func rv64CanResumeUserProvesFixedUserReturnEncoding() {
  withRv64Frame(user: true) { frame in
    let pc: UInt64 = 0x1_0000_2000
    let sp: UInt64 = 0x1_0000_9000
    let ssp: UInt64 = 0x1_0001_0000
    let state = Rv64SStatus.spie | Rv64SStatus.uxl64
    frame.storeWord(Rv64TrapLayout.sstatus, state)
    frame.storeWord(Rv64TrapLayout.sepc, pc)
    frame.storeWord(Rv64TrapLayout.sp, sp)
    frame.storeWord(Rv64TrapLayout.userSSP, ssp)

    var outcomes = [frame.canResumeUser(sv57: false)]
    frame.storeWord(Rv64TrapLayout.sepc, pc + 1)
    outcomes.append(frame.canResumeUser(sv57: false))
    frame.storeWord(Rv64TrapLayout.sepc, rvKernelHalfBase(sv57: false))
    outcomes.append(frame.canResumeUser(sv57: false))
    frame.storeWord(Rv64TrapLayout.sepc, pc)

    frame.storeWord(Rv64TrapLayout.sp, sp + 8)
    outcomes.append(frame.canResumeUser(sv57: false))
    frame.storeWord(Rv64TrapLayout.sp, 0x8000)
    outcomes.append(frame.canResumeUser(sv57: false))
    frame.storeWord(Rv64TrapLayout.sp, sp)

    frame.storeWord(Rv64TrapLayout.userSSP, 0)
    outcomes.append(frame.canResumeUser(sv57: false))
    frame.storeWord(Rv64TrapLayout.userSSP, ssp + 4)
    outcomes.append(frame.canResumeUser(sv57: false))
    frame.storeWord(Rv64TrapLayout.userSSP, rvKernelHalfBase(sv57: false))
    outcomes.append(frame.canResumeUser(sv57: false))
    frame.storeWord(Rv64TrapLayout.userSSP, ssp)

    frame.storeWord(Rv64TrapLayout.sstatus, Rv64SStatus.uxl64)
    outcomes.append(frame.canResumeUser(sv57: false))
    frame.storeWord(Rv64TrapLayout.sstatus, Rv64SStatus.spie | Rv64SStatus.uxl32)
    outcomes.append(frame.canResumeUser(sv57: false))
    frame.storeWord(
      Rv64TrapLayout.sstatus, state | Rv64TrapLayout.sstatusSPP)
    outcomes.append(frame.canResumeUser(sv57: false))
    frame.storeWord(Rv64TrapLayout.sstatus, state)

    frame.storeWord(Rv64TrapLayout.sepc, UInt64(1) << 47)
    outcomes.append(frame.canResumeUser(sv57: false))
    outcomes.append(frame.canResumeUser(sv57: true))
    #expect(outcomes == [true, false, false, false, false, false, false, false, false, false, false, false, true])
  }
}

@Test func rv64DebuggerWriteCostIsIndependentOfHistory() {
  withRv64Frame(user: false) { frame in
    let kernelBase = rvKernelHalfBase(sv57: false)
    let clock = ContinuousClock()
    func writes(_ count: Int) -> Duration {
      clock.measure {
        for index in 0..<count {
          guard frame.setDebuggerRegister(10, UInt64(index), sv57: false),
            frame.setDebuggerProgramCounter(kernelBase + 0x2000, sv57: false)
          else {
            Issue.record("debugger write refused")
            return
          }
        }
      }
    }
    let early = writes(2_000)
    _ = writes(100_000)
    let late = writes(2_000)
    print("rv64 debugger frame write pair: \(early / 2_000) early, \(late / 2_000) after 100,000 rounds")
    #expect(late < early * 8 + .milliseconds(5))
  }
}
