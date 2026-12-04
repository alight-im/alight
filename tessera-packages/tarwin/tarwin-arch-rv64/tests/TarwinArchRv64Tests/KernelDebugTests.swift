import TarwinArchRv64
import Testing

@Test func rv64KernelBreakInstructionDecodesOnlyArchitecturalEncodings() {
  #expect(Rv64KernelBreakInstruction(instruction: 0x9002) == .compressed)
  #expect(Rv64KernelBreakInstruction(instruction: 0xffff_9002) == .compressed)
  #expect(Rv64KernelBreakInstruction(instruction: 0x0010_0073) == .standard)
  #expect(Rv64KernelBreakInstruction(instruction: 0x0010_0073 & 0xffff) == nil)
  #expect(Rv64KernelBreakInstruction(instruction: 0) == nil)
  #expect(Rv64KernelBreakInstruction.compressed.instructionBytes == 2)
  #expect(Rv64KernelBreakInstruction.standard.instructionBytes == 4)
}

@Test func rv64KernelDebugTrapSeparatesBreakInstructionsAndTriggers() {
  let pc = rvKernelHalfBase(sv57: false) + 0x2000
  let standard = rv64KernelDebugTrap(
    cause: .breakpoint, fromUser: false, exceptionPC: pc, trapValue: 0,
    instruction: 0x0010_0073)
  #expect(standard == .breakInstruction(.standard))

  let compressed = rv64KernelDebugTrap(
    cause: .breakpoint, fromUser: false, exceptionPC: pc + 2, trapValue: 0,
    instruction: 0x9002)
  #expect(compressed == .breakInstruction(.compressed))

  let data: UInt64 = 0xffff_e000_4000_8000
  let trigger = rv64KernelDebugTrap(
    cause: .breakpoint, fromUser: false, exceptionPC: pc, trapValue: data,
    instruction: 0x0000_0067)
  #expect(trigger == .trigger(trapValue: data))
}

@Test func rv64KernelDebugTrapRefusesEvidenceOutsideKernelExecution() {
  let pc = rvKernelHalfBase(sv57: false) + 0x2000
  let user = rv64KernelDebugTrap(
    cause: .breakpoint, fromUser: true, exceptionPC: pc, trapValue: 0,
    instruction: 0x0010_0073)
  let otherCause = rv64KernelDebugTrap(
    cause: .illegalInstruction, fromUser: false, exceptionPC: pc, trapValue: 0,
    instruction: 0x0010_0073)
  let oddPC = rv64KernelDebugTrap(
    cause: .breakpoint, fromUser: false, exceptionPC: pc + 1, trapValue: 0,
    instruction: 0x0010_0073)
  let lowPC = rv64KernelDebugTrap(
    cause: .breakpoint, fromUser: false, exceptionPC: 0x1_0000_2000, trapValue: 0,
    instruction: 0x0010_0073)
  let sv48Noncanonical = rv64KernelDebugTrap(
    cause: .breakpoint, fromUser: false, exceptionPC: 0xff00_0000_0000_2000,
    trapValue: 0, instruction: 0x0010_0073, sv57: false)
  #expect(user == nil && otherCause == nil && oddPC == nil)
  #expect(lowPC == nil && sv48Noncanonical == nil)

  let sv57PC: UInt64 = 0xff00_0000_0000_2000
  #expect(
    rv64KernelDebugTrap(
      cause: .breakpoint, fromUser: false, exceptionPC: sv57PC, trapValue: 0,
      instruction: 0x0010_0073, sv57: true) == .breakInstruction(.standard))
}

@Test func rv64OrdinaryExceptionDispatchStillTreatsKernelDebugAsAKernelFault() {
  let empty = RvExpectedUserCopyFaults()
  let disposition = rvExceptionDisposition(
    cause: .breakpoint, trapValue: 0,
    exceptionPC: rvKernelHalfBase(sv57: false) + 0x2000,
    fromUser: false, copyFaults: empty)
  #expect(disposition == .kernelPanic)
}
