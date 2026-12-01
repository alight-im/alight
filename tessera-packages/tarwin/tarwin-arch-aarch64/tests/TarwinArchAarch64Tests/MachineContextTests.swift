import TarwinArchAarch64
import Testing

@Test func machineContextLayoutMatchesTheAssemblyContract() {
  #expect(ArmMachineContextLayout.x19 == 0)
  #expect(ArmMachineContextLayout.x30 == 88)
  #expect(ArmMachineContextLayout.stackPointer == 96)
  #expect(ArmMachineContextLayout.fpcr == 104)
  #expect(ArmMachineContextLayout.fpsr == 112)
  #expect(ArmMachineContextLayout.reserved == 120)
  #expect(ArmMachineContextLayout.vectors == 128)
  #expect(ArmMachineContextLayout.size == 640)
  #expect(ArmMachineContextLayout.alignment == 16)
  #expect(ArmMachineContextLayout.validStorage(address: 16, count: 640))
  #expect(!ArmMachineContextLayout.validStorage(address: 24, count: 640))
  #expect(!ArmMachineContextLayout.validStorage(address: 16, count: 639))
  #expect(ArmMachineContextLayout.validStackTop(0x1000))
  #expect(!ArmMachineContextLayout.validStackTop(0))
  #expect(!ArmMachineContextLayout.validStackTop(0x1008))
}

@Test func exceptionVectorSlotsUseArchitecturalVectorTableOrder() {
  #expect(ArmExceptionVectorSlot.currentSP0Sync.rawValue == 0)
  #expect(ArmExceptionVectorSlot.currentSP0SError.rawValue == 3)
  #expect(ArmExceptionVectorSlot.currentSPxSync.rawValue == 4)
  #expect(ArmExceptionVectorSlot.currentSPxSError.rawValue == 7)
  #expect(ArmExceptionVectorSlot.lowerA64Sync.rawValue == 8)
  #expect(ArmExceptionVectorSlot.lowerA64SError.rawValue == 11)
  #expect(ArmExceptionVectorSlot.lowerA32Sync.rawValue == 12)
  #expect(ArmExceptionVectorSlot.lowerA32SError.rawValue == 15)
  #expect(!ArmExceptionVectorSlot.currentSPxIRQ.isLowerEL)
  #expect(ArmExceptionVectorSlot.lowerA64IRQ.isLowerEL)
  #expect(ArmExceptionVectorSlot.lowerA64IRQ.isInterrupt)
  #expect(ArmExceptionVectorSlot.lowerA64FIQ.isInterrupt)
  #expect(!ArmExceptionVectorSlot.lowerA64Sync.isInterrupt)
  #expect(!ArmExceptionVectorSlot.lowerA64SError.isInterrupt)
}

@Test func trapAndMachineFramesKeepSharedOffsetsDistinct() {
  #expect(ArmTrapLayout.sp == 248)
  #expect(ArmTrapLayout.elr == 256)
  #expect(ArmTrapLayout.spsr == 264)
  #expect(ArmTrapLayout.esr == 272)
  #expect(ArmTrapLayout.tpidr == 280)
  #expect(ArmTrapLayout.fpcr == 288)
  #expect(ArmTrapLayout.fpsr == 296)
  #expect(ArmTrapLayout.vectors == 304)
  #expect(ArmTrapLayout.size == 816)
  #expect(ArmTrapLayout.vectorSlotKind == 816)
  #expect(ArmTrapLayout.faultAddress == 824)
  #expect(ArmTrapLayout.allocationSize == 832)
  #expect(ArmMachineContextLayout.fpcr != ArmTrapLayout.fpcr)
  #expect(ArmMachineContextLayout.vectors != ArmTrapLayout.vectors)
}
